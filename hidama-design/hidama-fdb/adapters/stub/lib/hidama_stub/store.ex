defmodule HidamaStub.Store do
  @moduledoc """
  The stub's relational store. TEST DOUBLE ONLY: the real store is FoundationDB; this one stands in
  for it so the Ecto adapter can be built before the hidama server's API exists.

  Rows are FDB key and value bytes, `(space, relation, key columns…)` to `(version, value
  columns…)`, packed with `Hidama.Tuple` as `domain/spec/Hidama/RelationalStore.lean` lays them out,
  in a `HidamaStub.Storage` (RocksDB) under a configurable data directory, so they persist across
  restarts.

  **Isolation.** This process is the single writer: commits run one at a time, each one's checks and
  operations read the latest version through the commit's own pending writes, and its writes go to
  storage as one atomic batch. A commit that names an older read version fails with `conflict` when
  a later commit wrote a key in a range its checks read, so commits are serializable, as FDB's
  are. Queries read a storage snapshot per version; the last #{100} versions are kept, and older
  ones (and every version before a restart) answer `transaction_too_old`.
  """

  use GenServer

  alias Hidama.Tuple
  alias HidamaStub.{Kanren, View}

  @meta_layout %{
    name: "schema",
    key_columns: [{"relation", 0x14}, {"version", 0x14}],
    value_columns: [{"name", 0x02}, {"key_columns", 0x05}, {"value_columns", 0x05}]
  }
  @families [0x01, 0x02, 0x05, 0x14, 0x21, 0x26]
  @default_fuel 10_000_000
  @kept_versions 100
  # Outside the tuple keyspace (no type code is 0xFF), as FDB's system keys are.
  @version_key <<0xFF, "hidama_stub/version">>
  @storage HidamaStub.Storage.RocksDB

  @doc "Opens the store in `:directory` (required) and registers it as `:name`."
  def start_link(options) do
    directory = Keyword.fetch!(options, :directory)
    GenServer.start_link(__MODULE__, directory, name: Keyword.get(options, :name, __MODULE__))
  end

  @doc "Empties the store back to the root schema row at version 0 (an Elixir call, not a wire request)."
  def reset(store \\ __MODULE__), do: GenServer.call(store, :reset)

  @doc """
  Remembers the current rows, so `restore/1` can bring them back as a new version: a test harness
  migrates once and restores before each test, since the stub has no SQL sandbox. Elixir calls, not
  wire requests.
  """
  def checkpoint(store \\ __MODULE__), do: GenServer.call(store, :checkpoint)
  def restore(store \\ __MODULE__), do: GenServer.call(store, :restore)

  @doc "The read view at `read_version` (`:latest` for the newest)."
  def snapshot(store, read_version), do: GenServer.call(store, {:snapshot, read_version})

  @doc "Runs a commit request inside the store process, so commits are serial."
  def commit(store, request), do: GenServer.call(store, {:commit, request}, 60_000)

  @impl GenServer
  def init(directory) do
    with {:ok, database} <- @storage.open(directory),
         {:ok, reader} <- @storage.snapshot(database) do
      version =
        case @storage.get(reader, @version_key) do
          {:ok, bytes} -> bytes |> Tuple.unpack() |> elem(1) |> hd()
          :not_found -> 0
        end

      {:ok, %{database: database, version: version, readers: %{version => reader}, writes: [], checkpoint: nil}}
    end
  end

  @impl GenServer
  def terminate(_reason, state) do
    Enum.each(Map.values(state.readers), &@storage.release/1)
    @storage.close(state.database)
  end

  @impl GenServer
  def handle_call(:reset, _from, state) do
    {:reply, :ok, write_version(state, [{:clear_range, <<>>, <<0xFF>>}], [<<>>], 0)}
  end

  def handle_call(:checkpoint, _from, state) do
    view = View.new(@storage, Map.fetch!(state.readers, state.version))
    {:reply, :ok, %{state | checkpoint: View.read_prefix(view, <<>>)}}
  end

  def handle_call(:restore, _from, %{checkpoint: nil} = state), do: {:reply, {:error, :no_checkpoint}, state}

  def handle_call(:restore, _from, state) do
    rows = Enum.reject(state.checkpoint, fn {key, _value} -> key == @version_key end)
    operations = [{:clear_range, <<>>, <<0xFF>>} | Enum.map(rows, fn {key, value} -> {:put, key, value} end)]
    {:reply, :ok, write_version(state, operations, [<<>>], state.version + 1)}
  end

  def handle_call({:snapshot, :latest}, _from, state),
    do: {:reply, {:ok, state.version, View.new(@storage, Map.fetch!(state.readers, state.version))}, state}

  def handle_call({:snapshot, read_version}, _from, state) do
    case Map.fetch(state.readers, read_version) do
      {:ok, reader} -> {:reply, {:ok, read_version, View.new(@storage, reader)}, state}
      :error -> {:reply, {:error, "transaction_too_old", []}, state}
    end
  end

  def handle_call({:commit, {space, variables, options, checks, operations}}, _from, state) do
    case run_commit(state, space, variables, options, checks, operations) do
      {:ok, view, written, allocated} ->
        version = state.version + 1
        {:reply, {:ok, version, allocated}, write_version(state, View.operations(view), written, version)}

      {:error, code, detail} ->
        {:reply, {:error, code, detail}, state}
    end
  end

  # One atomic batch: the operations and the new version number together.
  defp write_version(state, operations, written, version) do
    :ok = @storage.write(state.database, operations ++ [{:put, @version_key, Tuple.pack!([version])}])
    {:ok, reader} = @storage.snapshot(state.database)
    readers = Map.put(state.readers, version, reader)
    {kept, dropped} = Enum.split_with(readers, fn {kept_version, _reader} -> kept_version > version - @kept_versions end)
    Enum.each(dropped, fn {_version, old_reader} -> @storage.release(old_reader) end)
    writes = Enum.take([{version, written} | state.writes], @kept_versions)
    %{state | version: version, readers: Map.new(kept), writes: writes}
  end

  ## Reads, shared by queries and commit checks.

  @doc "An evaluation environment over one read view."
  def environment(view, space, options) do
    fuel = :counters.new(1, [])
    :counters.put(fuel, 1, Keyword.get(options, :fuel, @default_fuel))
    %{view: view, space: space, fuel: fuel}
  end

  @doc "The rows of `relation` in the environment's space whose key starts with `prefix`, in key order."
  def read_prefix(environment, relation, prefix) do
    record_read(Tuple.pack!([environment.space, relation | prefix]))
    View.rows(environment.view, environment.space, relation, prefix)
  end

  # A commit's checks record every range they read; those are its read-conflict ranges.
  defp record_read(prefix) do
    case Process.get(:hidama_stub_reads) do
      nil -> :ok
      reads -> Process.put(:hidama_stub_reads, [prefix | reads])
    end
  end

  @doc "The layouts of `relation` in `space`, by version; relation 0 is the meta-schema."
  def layouts(view, space, relation) do
    catalog_space = catalog_space(space, relation)
    meta = %{0 => @meta_layout}

    from_rows =
      View.read_prefix(view, Tuple.pack!([catalog_space, 0, relation]))
      |> Map.new(fn {key, value} ->
        {:ok, [_space, 0, ^relation, version]} = Tuple.unpack(key)
        {:ok, [_meta_version | columns]} = Tuple.unpack(value)
        {:ok, layout} = layout_of(columns)
        {version, layout}
      end)

    case relation do
      0 -> Map.merge(from_rows, meta)
      _other -> from_rows
    end
  end

  def catalogued?(view, space, relation), do: map_size(layouts(view, space, relation)) > 0

  defp catalog_space(_space, relation) when relation <= 0, do: 0
  defp catalog_space(space, _relation), do: space

  defp layout_of([name, key_columns, value_columns | _appended])
       when :erlang.is_binary(name) and :erlang.is_list(key_columns) and :erlang.is_list(value_columns) do
    with {:ok, keys} <- columns_of(key_columns),
         {:ok, values} <- columns_of(value_columns) do
      {:ok, %{name: name, key_columns: keys, value_columns: values}}
    end
  end

  defp layout_of(_columns), do: :error

  defp columns_of(columns) do
    Enum.reduce_while(columns, {:ok, []}, fn
      [name, family], {:ok, acc} when :erlang.is_binary(name) and family in @families ->
        {:cont, {:ok, acc ++ [{name, family}]}}

      _other, _acc ->
        {:halt, :error}
    end)
  end

  ## Commits

  defp run_commit(state, space, variables, options, checks, operations) do
    read_version = Keyword.get(options, :read_version, state.version)
    view = View.new(@storage, Map.fetch!(state.readers, state.version))

    with :ok <- run_checks(state, view, space, read_version, checks),
         {:ok, next_view, written, bindings} <- apply_operations(view, space, variables, operations, [], %{}) do
      {:ok, next_view, written, Enum.map(Enum.sort(Map.keys(bindings)), &Map.fetch!(bindings, &1))}
    end
  end

  defp run_checks(state, view, space, read_version, checks) do
    checks
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {{kind, goal}, index}, :ok ->
      Process.put(:hidama_stub_reads, [])
      environment = environment(view, space, [])
      result = Kanren.take(environment, Kanren.run(environment, 0, goal), 1)
      reads = Process.delete(:hidama_stub_reads)

      case {result, kind, conflicts?(state, read_version, reads)} do
        {{:error, reason}, _kind, _conflict} -> {:halt, {:error, Atom.to_string(reason), []}}
        {_result, _kind, true} -> {:halt, {:error, "conflict", []}}
        {{:ok, [_answer], _rest}, "none", false} -> {:halt, {:error, "check_failed", [index]}}
        {{:ok, [], _rest}, "some", false} -> {:halt, {:error, "check_failed", [index]}}
        {{:ok, _answers, _rest}, _kind, false} -> {:cont, :ok}
      end
    end)
  end

  defp conflicts?(state, read_version, reads) do
    Enum.any?(state.writes, fn {version, written} ->
      version > read_version and
        Enum.any?(written, fn written_prefix -> Enum.any?(reads, &overlaps?(&1, written_prefix)) end)
    end)
  end

  # A written key or cleared prefix overlaps a read prefix when one starts with the other.
  defp overlaps?(left, right) do
    shorter = min(byte_size(left), byte_size(right))
    binary_part(left, 0, shorter) == binary_part(right, 0, shorter)
  end

  defp apply_operations(view, _space, _variables, [], written, bindings), do: {:ok, view, written, bindings}

  defp apply_operations(view, space, variables, [operation | rest], written, bindings) do
    case apply_operation(view, space, variables, operation, bindings) do
      {:ok, next_view, writes, next_bindings} ->
        apply_operations(next_view, space, variables, rest, writes ++ written, next_bindings)

      {:error, code, detail} ->
        {:error, code, detail}
    end
  end

  defp apply_operation(view, space, _variables, {:allocate, level, relation}, bindings) do
    prefix = Tuple.pack!([space, relation])

    largest =
      View.read_prefix(view, prefix)
      |> Enum.flat_map(fn {key, _value} ->
        case Tuple.unpack(key) do
          {:ok, [_space, _relation, first | _rest]} when :erlang.is_integer(first) -> [first]
          _other -> []
        end
      end)
      |> Enum.max(fn -> 0 end)

    {:ok, view, [prefix], Map.put(bindings, level, largest + 1)}
  end

  defp apply_operation(view, space, _variables, {:assert, relation, keys, values}, bindings) do
    with {:ok, key_elements} <- ground(keys, bindings),
         {:ok, value_elements} <- ground(values, bindings),
         {:ok, version, layout} <- latest_layout(view, space, relation),
         :ok <- conforms(relation, layout, key_elements, value_elements),
         :ok <- valid_rule(relation, value_elements),
         :ok <- catalog_add(view, space, relation, key_elements, value_elements) do
      key = Tuple.pack!([space, relation | key_elements])
      {:ok, View.put(view, key, Tuple.pack!([version | value_elements])), [key], bindings}
    end
  end

  defp apply_operation(_view, _space, _variables, {:retract, 0, keys}, _bindings),
    do: {:error, "catalog_refused", Enum.map(keys, &atom_value/1)}

  defp apply_operation(view, space, _variables, {:retract, relation, keys}, bindings) do
    with {:ok, key_elements} <- ground(keys, bindings),
         {:ok, _version, _layout} <- latest_layout(view, space, relation) do
      key = Tuple.pack!([space, relation | key_elements])
      {:ok, View.delete(view, key), [key], bindings}
    end
  end

  defp apply_operation(_view, _space, _variables, {:retract_prefix, 0, _keys}, _bindings),
    do: {:error, "catalog_refused", [0]}

  defp apply_operation(view, space, _variables, {:retract_prefix, relation, keys}, bindings) do
    with {:ok, key_elements} <- ground(keys, bindings),
         {:ok, _version, _layout} <- latest_layout(view, space, relation) do
      prefix = Tuple.pack!([space, relation | key_elements])

      {:ok, View.clear_prefix(view, prefix), [prefix], bindings}
    end
  end

  # A rule row (relation -1) must parse as a clause, or no query could run it.
  defp valid_rule(-1, value) do
    case Kanren.valid_rule?(value) do
      true -> :ok
      false -> {:error, "nonconforming", [-1]}
    end
  end

  defp valid_rule(_relation, _value), do: :ok

  defp atom_value({:atom, element}), do: element
  defp atom_value(_other), do: []

  defp ground(terms, bindings) do
    Enum.reduce_while(terms, {:ok, []}, fn
      {:atom, element}, {:ok, acc} ->
        {:cont, {:ok, acc ++ [element]}}

      {:level, level}, {:ok, acc} ->
        case Map.fetch(bindings, level) do
          {:ok, value} -> {:cont, {:ok, acc ++ [value]}}
          :error -> {:halt, {:error, "instantiation", []}}
        end

      _pair, _acc ->
        {:halt, {:error, "instantiation", []}}
    end)
  end

  defp latest_layout(view, space, relation) do
    case layouts(view, space, relation) do
      empty when map_size(empty) == 0 ->
        {:error, "unknown_relation", [relation]}

      layouts ->
        version = layouts |> Map.keys() |> Enum.max()
        {:ok, version, Map.fetch!(layouts, version)}
    end
  end

  defp conforms(relation, layout, keys, values) do
    case families_match?(layout.key_columns, keys) and families_match?(layout.value_columns, values) do
      true -> :ok
      false -> {:error, "nonconforming", [relation]}
    end
  end

  defp families_match?(columns, elements) do
    length(columns) == length(elements) and
      Enum.all?(Enum.zip(columns, elements), fn {{_name, family}, element} -> family_of(element) == family end)
  end

  defp family_of({:bytes, _value}), do: 0x01
  defp family_of(value) when :erlang.is_binary(value), do: 0x02
  defp family_of(value) when :erlang.is_list(value), do: 0x05
  defp family_of(value) when :erlang.is_integer(value), do: 0x14
  defp family_of({:double, _bits}), do: 0x21
  defp family_of(value) when :erlang.is_boolean(value), do: 0x26

  # Catalog.add of RelationalStore.lean, for rows of relation 0.
  defp catalog_add(view, space, 0, [relation, version], values) do
    existing = layouts(view, space, relation)

    with {:ok, layout} <- layout_of(values),
         true <- space == catalog_space(space, relation),
         false <- Map.has_key?(existing, version),
         true <- Enum.all?(Map.values(existing), &(&1.key_columns == layout.key_columns)),
         true <- relation != 0 or meta_extension?(layout) do
      :ok
    else
      _refused -> {:error, "catalog_refused", [relation, version]}
    end
  end

  defp catalog_add(_view, _space, _relation, _keys, _values), do: :ok

  defp meta_extension?(layout) do
    layout.key_columns == @meta_layout.key_columns and
      List.starts_with?(layout.value_columns, @meta_layout.value_columns)
  end
end
