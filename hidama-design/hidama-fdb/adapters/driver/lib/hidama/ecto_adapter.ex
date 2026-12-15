defmodule Hidama.EctoAdapter do
  @moduledoc """
  Ecto adapter for the hidama store, over the logic API on HTTP/3 (`docs/design/ecto-wire-v1.md`).

  There is no SQL. Ecto's query AST becomes microKanren goals, and changesets become commits; both go
  to the hidama server, whose evaluator runs them against the relational store in FoundationDB. Every
  operation is one strictly serializable FDB transaction, and a query pages through `resume`
  continuations, so no transaction passes FDB's 5 s and 10 MB limits.

  Each Ecto table is a base relation plus one relation per nullable column, where nil is an absent
  row, as `docs/design/ecto-adapter-layout.md` describes (ETNF,
  the owner's decision of 2026-12-05). Slice 1 of V-Sekai-fire/hidama-netphysd#59 implements insert,
  get, update and delete, the `where field == value` / `is_nil` queries they need, and the minimal
  DDL that `Ecto.Migrator` needs to create tables. Other query forms raise `ArgumentError` until
  their slice lands.

  Configuration: `:host` (default `"localhost"`), `:port` (default 4790), `:cacertfile`, `:space`
  (default 1).
  """

  @behaviour Ecto.Adapter
  @behaviour Ecto.Adapter.Schema
  @behaviour Ecto.Adapter.Queryable
  @behaviour Ecto.Adapter.Migration

  alias Hidama.{Connection, Layout, Wire}

  @impl Ecto.Adapter
  defmacro __before_compile__(_env), do: :ok

  @impl Ecto.Adapter
  def ensure_all_started(_config, type), do: Application.ensure_all_started(:hidama, type)

  @impl Ecto.Adapter
  def init(config) do
    repository = Keyword.fetch!(config, :repo)
    connection = Module.concat(repository, Hidama.Connection)

    connection_options = [
      name: connection,
      host: Keyword.get(config, :host, "localhost"),
      port: Keyword.get(config, :port, 4790),
      cacertfile: Keyword.get(config, :cacertfile)
    ]

    meta = %{connection: connection, space: Keyword.get(config, :space, 1)}
    {:ok, Supervisor.child_spec({Connection, connection_options}, id: connection), meta}
  end

  @impl Ecto.Adapter
  def checkout(_adapter_meta, _config, function), do: function.()

  @impl Ecto.Adapter
  def checked_out?(_adapter_meta), do: false

  ## Types: Ecto values to tuple elements and back (the table in ecto-adapter-layout.md).

  @impl Ecto.Adapter
  def dumpers(:binary_id, type), do: [type, Ecto.UUID, &bytes/1]
  def dumpers(:uuid, type), do: [type, absent_or(&bytes/1)]
  def dumpers(:binary, type), do: [type, absent_or(&bytes/1)]
  def dumpers(:float, type), do: [type, absent_or(&double/1)]
  def dumpers(:decimal, type), do: [type, absent_or(&decimal_text/1)]
  def dumpers(:date, type), do: [type, absent_or(&Layout.date_to_days/1)]

  def dumpers(time, type) when time in [:time, :time_usec],
    do: [type, absent_or(&Layout.time_to_microseconds/1)]

  def dumpers(naive, type) when naive in [:naive_datetime, :naive_datetime_usec],
    do: [type, absent_or(&Layout.naive_to_microseconds/1)]

  def dumpers(utc, type) when utc in [:utc_datetime, :utc_datetime_usec],
    do: [type, absent_or(&Layout.utc_to_microseconds/1)]

  def dumpers(:map, type), do: [type, absent_or(&json/1)]
  def dumpers({:map, _value_type}, type), do: [type, absent_or(&json/1)]
  def dumpers(_primitive, type), do: [type]

  @impl Ecto.Adapter
  def loaders(:binary_id, type), do: [Ecto.UUID, type]
  def loaders(:float, type), do: [absent_or(&load_float/1), type]
  def loaders(:decimal, type), do: [absent_or(&load_decimal/1), type]
  def loaders(:date, type), do: [absent_or(&Layout.days_to_date/1), type]

  def loaders(time, type) when time in [:time, :time_usec],
    do: [absent_or(&Layout.microseconds_to_time/1), type]

  def loaders(naive, type) when naive in [:naive_datetime, :naive_datetime_usec],
    do: [absent_or(&Layout.microseconds_to_naive/1), type]

  def loaders(utc, type) when utc in [:utc_datetime, :utc_datetime_usec],
    do: [absent_or(&Layout.microseconds_to_utc/1), type]

  def loaders(:map, type), do: [absent_or(&load_json/1), type]
  def loaders({:map, _value_type}, type), do: [absent_or(&load_json/1), type]
  def loaders(_primitive, type), do: [type]

  # An absent column (nil) passes every conversion unchanged.
  defp absent_or(convert),
    do: fn
      nil -> {:ok, nil}
      value -> convert.(value)
    end

  defp bytes(value) when :erlang.is_binary(value), do: {:ok, {:bytes, value}}
  defp bytes(_value), do: :error
  defp double(value) when :erlang.is_float(value), do: {:ok, Hidama.Tuple.double(value)}
  defp double(value) when :erlang.is_integer(value), do: {:ok, Hidama.Tuple.double(value * 1.0)}
  defp decimal_text(%Decimal{} = value), do: {:ok, Decimal.to_string(value, :normal)}
  defp json(value), do: {:ok, JSON.encode!(value)}
  defp load_float(value) when :erlang.is_float(value), do: {:ok, value}
  defp load_float(value) when :erlang.is_integer(value), do: {:ok, value * 1.0}
  defp load_decimal(value) when :erlang.is_binary(value), do: {:ok, Decimal.new(value)}

  defp load_json(value) when :erlang.is_binary(value) do
    case JSON.decode(value) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _reason} -> :error
    end
  end

  ## Schema: changesets to commits.

  @impl Ecto.Adapter.Schema
  def autogenerate(:id), do: nil
  def autogenerate(:embed_id), do: Ecto.UUID.generate()
  def autogenerate(:binary_id), do: Ecto.UUID.bingenerate()

  @impl Ecto.Adapter.Schema
  def insert(adapter_meta, schema_meta, fields, _on_conflict, returning, _options) do
    {:ok, relation} = relation!(adapter_meta, schema_meta.prefix, schema_meta.source)

    case commit_inserts(adapter_meta, relation, [fields]) do
      {:ok, [row]} -> {:ok, returned(row, returning)}
      {:error, :duplicate_key} -> {:invalid, [unique: "#{schema_meta.source}_pkey"]}
    end
  end

  @impl Ecto.Adapter.Schema
  def insert_all(
        adapter_meta,
        schema_meta,
        _header,
        rows,
        _on_conflict,
        returning,
        _placeholders,
        _options
      ) do
    {:ok, relation} = relation!(adapter_meta, schema_meta.prefix, schema_meta.source)

    case commit_inserts(adapter_meta, relation, rows) do
      {:ok, written} ->
        case returning do
          [] ->
            {length(written), nil}

          fields ->
            {length(written),
             Enum.map(written, fn row ->
               Enum.map(fields, &Layout.decode(Map.get(row, Atom.to_string(&1))))
             end)}
        end

      {:error, :duplicate_key} ->
        raise Ecto.ConstraintError, type: :unique, constraint: "#{schema_meta.source}_pkey"
    end
  end

  # One commit for all rows: allocate a key where the row has none, refuse a key that exists.
  defp commit_inserts(adapter_meta, relation, rows) do
    plans = Enum.map(rows, &Layout.row_of_fields(relation, Map.new(&1)))

    {operations, absent_keys, variables} =
      Enum.reduce(plans, {[], [], 0}, &insert_operations(relation, &1, &2))

    checks = Enum.map(absent_keys, fn {:absent, key} -> Wire.check("none", Layout.row_goal(relation, key)) end)

    case commit(adapter_meta, variables, [], checks, operations) do
      {:ok, allocated} -> {:ok, Layout.fill_allocated(relation, plans, allocated)}
      {:error, "check_failed", _detail} -> {:error, :duplicate_key}
    end
  end

  defp insert_operations(relation, %{allocate: nil} = plan, {operations, checks, level}) do
    key = Enum.map(plan.key, &Wire.atom/1)
    {operations ++ Layout.insert_operations(relation, plan, key), checks ++ [{:absent, key}], level}
  end

  defp insert_operations(relation, plan, {operations, checks, level}) do
    key = [Wire.variable(level)]

    {operations ++ [Wire.allocate(level, relation.id) | Layout.insert_operations(relation, plan, key)], checks, level + 1}
  end

  @impl Ecto.Adapter.Schema
  def update(adapter_meta, schema_meta, fields, filters, returning, _options) do
    {:ok, relation} = relation!(adapter_meta, schema_meta.prefix, schema_meta.source)

    change_row(adapter_meta, relation, filters, fn current ->
      updated = Map.merge(current, Layout.by_name(fields))
      {Layout.write_operations(relation, Layout.row_of_fields(relation, updated)), updated}
    end)
    |> case do
      {:ok, row} -> {:ok, returned(row, returning)}
      {:error, :stale} -> {:error, :stale}
    end
  end

  @impl Ecto.Adapter.Schema
  def delete(adapter_meta, schema_meta, filters, returning, _options) do
    {:ok, relation} = relation!(adapter_meta, schema_meta.prefix, schema_meta.source)

    change_row(adapter_meta, relation, filters, fn current ->
      {Layout.retract_operations(relation, Layout.row_of_fields(relation, current)), current}
    end)
    |> case do
      {:ok, row} -> {:ok, returned(row, returning)}
      {:error, :stale} -> {:error, :stale}
    end
  end

  # Reads the row the filters name, then commits at that read version with a check that the row is
  # still exactly as read; a row changed in between is a conflict, read again.
  defp change_row(adapter_meta, relation, filters, change, attempts \\ 3) do
    with {:ok, [current], read_version} <-
           read_rows(adapter_meta, relation, Layout.by_name(filters)),
         {operations, changed} = change.(current),
         unchanged = Wire.check("some", Layout.exact_row_goal(relation, current)),
         {:ok, _allocated} <-
           commit(adapter_meta, 0, [read_version: read_version], [unchanged], operations) do
      {:ok, changed}
    else
      {:ok, _none_or_many, _read_version} ->
        {:error, :stale}

      {:error, "conflict", _detail} when attempts > 1 ->
        change_row(adapter_meta, relation, filters, change, attempts - 1)

      {:error, "check_failed", _detail} ->
        {:error, :stale}
    end
  end

  ## Queryable: Ecto queries to goals.

  @impl Ecto.Adapter.Queryable
  def prepare(operation, query), do: {:nocache, {operation, query}}

  @impl Ecto.Adapter.Queryable
  def execute(adapter_meta, _query_meta, {:nocache, {:all, query}}, params, _options) do
    {source, schema, prefix} = Hidama.Query.only_source!(query)
    {:ok, relation} = relation!(adapter_meta, query.prefix || prefix, source)

    {:ok, rows, _read_version} =
      read_rows(adapter_meta, relation, Hidama.Query.equalities!(query, schema, params))

    selected = Enum.map(rows, &Hidama.Query.select_row(query, schema, &1))
    {length(selected), selected}
  end

  def execute(_adapter_meta, _query_meta, {:nocache, {operation, _query}}, _params, _options),
    do:
      raise(
        ArgumentError,
        "Hidama.EctoAdapter does not support #{operation} queries yet (V-Sekai-fire/hidama-netphysd#59)"
      )

  @impl Ecto.Adapter.Queryable
  def stream(_adapter_meta, _query_meta, _query_cache, _params, _options),
    do:
      raise(
        ArgumentError,
        "Hidama.EctoAdapter does not support Repo.stream yet (V-Sekai-fire/hidama-netphysd#59)"
      )

  # The rows whose columns equal `equalities` (column name to element, nil for absent), every page.
  defp read_rows(adapter_meta, relation, equalities) do
    {goal, variables} = Layout.match_goal(relation, equalities)
    projection = Enum.map(0..(variables - 1)//1, &Wire.variable/1)
    request = Wire.query(adapter_meta.space, variables, goal, projection)

    with {:ok, answers, read_version} <- all_pages(adapter_meta, request, []) do
      {:ok, Enum.map(answers, &Layout.row_of_answer(relation, &1)), read_version}
    end
  end

  defp all_pages(adapter_meta, request, acc) do
    {:ok, frames} = Connection.request(adapter_meta.connection, request)

    Enum.reduce(frames, {acc, nil}, fn
      ["answers", answers], {rows, terminal} -> {rows ++ answers, terminal}
      terminal, {rows, nil} -> {rows, terminal}
    end)
    |> case do
      {rows, ["done", read_version]} -> {:ok, rows, read_version}
      {rows, ["more", continuation]} -> all_pages(adapter_meta, Wire.resume(continuation), rows)
      {_rows, ["error", code, detail]} -> raise_error(code, detail)
    end
  end

  defp commit(adapter_meta, variables, options, checks, operations) do
    request = Wire.commit(adapter_meta.space, variables, options, checks, operations)
    {:ok, [response]} = Connection.request(adapter_meta.connection, request)

    case response do
      ["committed", _version, allocated] -> {:ok, allocated}
      ["error", code, detail] when code in ["check_failed", "conflict"] -> {:error, code, detail}
      ["error", code, detail] -> raise_error(code, detail)
    end
  end

  defp returned(row, fields),
    do: Enum.map(fields, &{&1, Layout.decode(Map.get(row, Atom.to_string(&1)))})

  defp raise_error(code, detail),
    do: raise(RuntimeError, "hidama server answered #{code} #{inspect(detail)}")

  defp relation!(adapter_meta, prefix, source) do
    name = Layout.relation_name(prefix, source)

    case Layout.lookup(adapter_meta, name) do
      {:ok, relation} ->
        {:ok, relation}

      :error ->
        raise ArgumentError,
              "relation #{inspect(name)} is not catalogued in space #{adapter_meta.space}"
    end
  end

  @doc false
  def query_catalog(adapter_meta, request), do: all_pages(adapter_meta, request, [])

  @doc false
  def commit_catalog(adapter_meta, variables, checks, operations),
    do: commit(adapter_meta, variables, [], checks, operations)

  ## Migration: DDL to catalog commits.

  @impl Ecto.Adapter.Migration
  def supports_ddl_transaction?, do: false

  @impl Ecto.Adapter.Migration
  def lock_for_migrations(_adapter_meta, _options, function), do: function.()

  @impl Ecto.Adapter.Migration
  def execute_ddl(adapter_meta, command, _options) do
    case command do
      {:create, %Ecto.Migration.Table{} = table, columns} ->
        create_table(adapter_meta, table, columns, :create)

      {:create_if_not_exists, %Ecto.Migration.Table{} = table, columns} ->
        create_table(adapter_meta, table, columns, :create_if_not_exists)

      # Unique indexes become checks in the constraints slice; until then an index is not recorded.
      {kind, %Ecto.Migration.Index{}} when kind in [:create, :create_if_not_exists] ->
        {:ok, []}

      other ->
        raise ArgumentError,
              "Hidama.EctoAdapter does not support the DDL command #{inspect(elem(other, 0))} yet"
    end
  end

  defp create_table(adapter_meta, table, columns, mode) do
    name = Layout.relation_name(table.prefix, to_string(table.name))

    case {Layout.lookup(adapter_meta, name), mode} do
      {{:ok, _relation}, :create_if_not_exists} ->
        {:ok, []}

      {{:ok, _relation}, :create} ->
        raise ArgumentError, "relation #{inspect(name)} already exists"

      {:error, _mode} ->
        :ok = Layout.create(adapter_meta, name, columns)
        {:ok, []}
    end
  end
end
