defmodule Hidama.Layout do
  @moduledoc """
  How an Ecto table lies in the store (`docs/design/ecto-adapter-layout.md`). The base relation,
  named after the table, holds the key (the primary key, or a hidden `_row` integer when the table
  has none) and the `null: false` columns. Each nullable column is its own relation, named
  `table/column`, keyed by the same key; nil is no row there, never a value. Catalog commits create
  them all at once.
  """

  alias Hidama.{EctoAdapter, Wire}

  @row_key "_row"
  @epoch_date ~D[1970-01-01]
  @epoch_naive ~N[1970-01-01 00:00:00.000000]

  defstruct [:id, :name, :key_columns, :value_columns, satellites: []]

  @doc "Fields or filters keyed by column name strings."
  def by_name(fields), do: Map.new(fields, fn {name, value} -> {to_string(name), value} end)

  def relation_name(nil, source), do: source
  def relation_name(prefix, source), do: "#{prefix}.#{source}"

  @doc """
  The latest catalogued layout of the table named `name`: its base relation and its nullable
  columns' relations, read in one query over the names from `name` up to `name <> "0"`.
  """
  def lookup(adapter_meta, name) do
    names = Wire.variable(2)

    goal =
      Wire.conj([
        Wire.relation(0, [Wire.variable(0), Wire.variable(1)], [names, Wire.variable(3), Wire.variable(4)]),
        Wire.compare(">=", names, Wire.atom(name)),
        Wire.compare("<", names, Wire.atom(name <> "0"))
      ])

    {:ok, answers, _read_version} = EctoAdapter.query_catalog(adapter_meta, Wire.query(adapter_meta.space, 5, goal, Enum.map(0..4, &Wire.variable/1)))

    latest =
      answers
      |> Enum.group_by(fn [[0, id] | _rest] -> id end)
      |> Enum.map(fn {_id, versions} -> Enum.max_by(versions, fn [_id, [0, version] | _rest] -> version end) end)
      |> Enum.map(fn [[0, id], _version, [0, relation_name], [0, key_columns], [0, value_columns]] -> {id, relation_name, key_columns, value_columns} end)

    satellites =
      for {id, relation_name, _keys, [[column, _family]]} <- latest, relation_name == name <> "/" <> column do
        %{id: id, column: column}
      end

    case Enum.find(latest, fn {_id, relation_name, _keys, _values} -> relation_name == name end) do
      nil ->
        :error

      {id, _name, key_columns, value_columns} ->
        {:ok,
         %__MODULE__{
           id: id,
           name: name,
           key_columns: Enum.map(key_columns, fn [column, family] -> {column, family} end),
           value_columns: Enum.map(value_columns, fn [column, _family] -> column end),
           satellites: Enum.sort_by(satellites, & &1.id)
         }}
    end
  end

  @doc """
  Catalogues an Ecto `create table` in one commit: the base relation, and one relation per
  nullable column, each with an allocated id.
  """
  def create(adapter_meta, name, columns) do
    added = for {:add, column, type, options} <- columns, do: {Atom.to_string(column), type, options}

    key_columns =
      case for({column, type, options} <- added, Keyword.get(options, :primary_key, false), do: [column, family(type)]) do
        [] -> [[@row_key, 0x14]]
        keys -> keys
      end

    key_names = Enum.map(key_columns, &hd/1)
    others = for {column, type, options} <- added, column not in key_names, do: {column, family(type), Keyword.get(options, :null, true)}
    base_columns = for {column, family, false} <- others, do: [column, family]
    nullable = for {column, family, true} <- others, do: [column, family]

    relations = [{name, base_columns} | Enum.map(nullable, fn [column, _family] = value_column -> {name <> "/" <> column, [value_column]} end)]
    count = length(relations)

    operations =
      relations
      |> Enum.with_index()
      |> Enum.flat_map(fn {{relation_name, value_columns}, level} ->
        [
          Wire.allocate(level, 0),
          Wire.assert(0, [Wire.variable(level), Wire.atom(0)], [Wire.atom(relation_name), Wire.atom(key_columns), Wire.atom(value_columns)])
        ]
      end)

    taken = Wire.check("none", Wire.fresh(4, Wire.relation(0, [Wire.variable(0), Wire.variable(1)], [Wire.atom(name), Wire.variable(2), Wire.variable(3)])))

    case EctoAdapter.commit_catalog(adapter_meta, count, [taken], operations) do
      {:ok, _allocated} -> :ok
      {:error, "check_failed", _detail} -> :ok
    end
  end

  @doc "The tuple family of an Ecto migration type (the table in ecto-adapter-layout.md)."
  def family(type) do
    case type do
      %Ecto.Migration.Reference{type: reference_type} -> family(reference_type)
      integer when integer in [:id, :serial, :bigserial, :integer, :bigint, :smallint] -> 0x14
      text when text in [:string, :text, :varchar, :citext, :decimal, :numeric, :map, :jsonb, :json] -> 0x02
      bytes when bytes in [:binary, :binary_id, :uuid, :bytea, :bitstring, :bit] -> 0x01
      :boolean -> 0x26
      float when float in [:float, :real, :double] -> 0x21
      {:array, _element} -> 0x05
      {:map, _value} -> 0x02
      _time -> 0x14
    end
  end

  @doc """
  A row's key, its base values and its nullable columns (each `{satellite, value or nil}`), from its
  fields. `allocate` is true when the key is a single integer the server allocates.
  """
  def row_of_fields(%__MODULE__{} = relation, fields) do
    by_name = Map.new(fields, fn {name, value} -> {to_string(name), value} end)
    key = Enum.map(relation.key_columns, fn {column, _family} -> Map.get(by_name, column) end)

    allocate =
      case {key, relation.key_columns} do
        {[nil], [{_column, 0x14}]} -> true
        _given -> nil
      end

    values =
      Enum.map(relation.value_columns, fn column ->
        case Map.get(by_name, column) do
          nil -> raise ArgumentError, "null value in column #{inspect(column)} of #{inspect(relation.name)} violates not-null constraint"
          value -> value
        end
      end)

    satellites = Enum.map(relation.satellites, &{&1, Map.get(by_name, &1.column)})
    %{key: key, values: values, satellites: satellites, allocate: allocate, row: by_name}
  end

  @doc "Puts each allocated key into its row, in order."
  def fill_allocated(relation, plans, allocated) do
    [{key_column, _family}] = Enum.take(relation.key_columns, 1)

    {rows, []} =
      Enum.map_reduce(plans, allocated, fn
        %{allocate: true, row: row}, [value | rest] -> {Map.put(row, key_column, value), rest}
        %{row: row}, rest -> {row, rest}
      end)

    rows
  end

  @doc "The asserts of a new row under `key` (terms): the base row and each present nullable column."
  def insert_operations(relation, plan, key) do
    present = for {satellite, value} <- plan.satellites, value != nil, do: Wire.assert(satellite.id, key, [Wire.atom(value)])
    [Wire.assert(relation.id, key, Enum.map(plan.values, &Wire.atom/1)) | present]
  end

  @doc "The writes that make the stored row equal `plan`: a nil column's row is retracted."
  def write_operations(relation, plan) do
    key = Enum.map(plan.key, &Wire.atom/1)

    columns =
      Enum.map(plan.satellites, fn
        {satellite, nil} -> Wire.retract(satellite.id, key)
        {satellite, value} -> Wire.assert(satellite.id, key, [Wire.atom(value)])
      end)

    [Wire.assert(relation.id, key, Enum.map(plan.values, &Wire.atom/1)) | columns]
  end

  @doc "The retracts that delete the row with `key` from every relation of the table."
  def retract_operations(relation, plan) do
    key = Enum.map(plan.key, &Wire.atom/1)
    [Wire.retract(relation.id, key) | Enum.map(relation.satellites, &Wire.retract(&1.id, key))]
  end

  @doc "A goal true when the row with `key` exists, whatever its values."
  def row_goal(relation, key) do
    count = length(relation.value_columns)
    Wire.fresh(count, Wire.relation(relation.id, key, Enum.map(0..(count - 1)//1, &Wire.variable/1)))
  end

  @doc "A goal true when the row is exactly as read, absent nullable columns included (at depth 0)."
  def exact_row_goal(relation, row) do
    plan = row_of_fields(relation, row)
    key = Enum.map(plan.key, &Wire.atom/1)

    columns =
      Enum.map(plan.satellites, fn
        {satellite, nil} -> absent(satellite, key, 0)
        {satellite, value} -> Wire.relation(satellite.id, key, [Wire.atom(value)])
      end)

    Wire.conj([Wire.relation(relation.id, key, Enum.map(plan.values, &Wire.atom/1)) | columns])
  end

  # True when the nullable column has no row under `key`; `depth` is the variables in scope.
  defp absent(satellite, key, depth), do: Wire.negation(Wire.fresh(1, Wire.relation(satellite.id, key, [Wire.variable(depth)])))

  @doc """
  A goal over one variable per column (keys, base values, then nullable columns) that binds the
  columns in `equalities` (column name to element, nil for absent) before reading, so a bound key is
  a point read. A nullable column that has no row stays an unbound variable in the answer.
  """
  def match_goal(relation, equalities) do
    key_names = Enum.map(relation.key_columns, &elem(&1, 0))
    base_names = key_names ++ relation.value_columns
    total = length(base_names) + length(relation.satellites)
    key = Enum.map(0..(length(key_names) - 1)//1, &Wire.variable/1)

    bindings =
      for {column, index} <- Enum.with_index(base_names), Map.has_key?(equalities, column) do
        case Map.fetch!(equalities, column) do
          nil -> Wire.disj([])
          value -> Wire.unify(Wire.variable(index), Wire.atom(value))
        end
      end

    base = Wire.relation(relation.id, key, Enum.map(length(key_names)..(length(base_names) - 1)//1, &Wire.variable/1))

    columns =
      relation.satellites
      |> Enum.with_index(length(base_names))
      |> Enum.map(fn {satellite, index} ->
        present = Wire.relation(satellite.id, key, [Wire.variable(index)])

        case Map.fetch(equalities, satellite.column) do
          {:ok, nil} -> absent(satellite, key, total)
          {:ok, value} -> Wire.conj([Wire.unify(Wire.variable(index), Wire.atom(value)), present])
          :error -> Wire.disj([present, absent(satellite, key, total)])
        end
      end)

    {Wire.conj(bindings ++ [base | columns]), total}
  end

  @doc "A row (column name to element, nil when absent) from one reified answer."
  def row_of_answer(relation, answer) do
    names = Enum.map(relation.key_columns, &elem(&1, 0)) ++ relation.value_columns ++ Enum.map(relation.satellites, & &1.column)

    Map.new(Enum.zip(names, answer), fn
      {column, [0, element]} -> {column, element}
      {column, [1, _unbound]} -> {column, nil}
    end)
  end

  @doc "An element as Ecto receives it, before its loaders: bytes and doubles unwrapped."
  def decode({:bytes, value}), do: value
  def decode({:double, bits}), do: <<bits::unsigned-big-64>> |> then(fn <<value::float-big-64>> -> value end)
  def decode(list) when :erlang.is_list(list), do: Enum.map(list, &decode/1)
  def decode(value), do: value

  ## Time: integers in tuple order, so comparisons on them are tuple comparisons.

  def date_to_days(%Date{} = date), do: {:ok, Date.diff(date, @epoch_date)}
  def days_to_date(days) when :erlang.is_integer(days), do: {:ok, Date.add(@epoch_date, days)}

  def time_to_microseconds(%Time{} = time) do
    {seconds, microseconds} = Time.to_seconds_after_midnight(time)
    {:ok, seconds * 1_000_000 + microseconds}
  end

  def microseconds_to_time(value) when :erlang.is_integer(value),
    do: {:ok, Time.from_seconds_after_midnight(div(value, 1_000_000), {rem(value, 1_000_000), 6})}

  def naive_to_microseconds(%NaiveDateTime{} = value), do: {:ok, NaiveDateTime.diff(value, @epoch_naive, :microsecond)}
  def microseconds_to_naive(value) when :erlang.is_integer(value), do: {:ok, NaiveDateTime.add(@epoch_naive, value, :microsecond)}
  def utc_to_microseconds(%DateTime{} = value), do: {:ok, DateTime.to_unix(value, :microsecond)}
  def microseconds_to_utc(value) when :erlang.is_integer(value), do: DateTime.from_unix(value, :microsecond)
end
