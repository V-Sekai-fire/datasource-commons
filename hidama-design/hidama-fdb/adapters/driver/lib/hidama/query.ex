defmodule Hidama.Query do
  @moduledoc """
  Ecto's query AST to the equalities and selections of one relation goal. Slice 1 of
  V-Sekai-fire/hidama-netphysd#59: one source, `where` as a conjunction of `field == value` and
  `is_nil(field)`, and `select` of fields. Every other form raises `ArgumentError` naming itself.
  """

  alias Ecto.Query.BooleanExpr
  alias Hidama.Layout

  @doc "The query's one source, or `ArgumentError` for a form slice 1 lacks."
  def only_source!(%Ecto.Query{} = query) do
    unsupported =
      [
        joins: query.joins != [],
        order_by: query.order_bys != [],
        limit: query.limit != nil,
        offset: query.offset != nil,
        group_by: query.group_bys != [],
        having: query.havings != [],
        distinct: query.distinct != nil,
        combinations: query.combinations != [],
        windows: query.windows != [],
        lock: query.lock != nil
      ]
      |> Enum.filter(&elem(&1, 1))
      |> Enum.map(&elem(&1, 0))

    case {unsupported, elem(query.sources, 0)} do
      {[], {source, schema, prefix}} when :erlang.is_binary(source) -> {source, schema, prefix}
      {[], other} -> unsupported!("the source #{inspect(other)}")
      {forms, _source} -> unsupported!(Enum.join(forms, ", "))
    end
  end

  @doc "The `where` clauses as a map of column name to element (nil for `is_nil`)."
  def equalities!(%Ecto.Query{wheres: wheres}, schema, params) do
    Enum.reduce(wheres, %{}, fn
      %BooleanExpr{op: :and, expr: expression}, acc -> Map.merge(acc, conjunction(expression, schema, params))
      %BooleanExpr{op: operator}, _acc -> unsupported!("#{operator} between where clauses")
    end)
  end

  defp conjunction(expression, schema, params) do
    case expression do
      {:and, _meta, [left, right]} ->
        Map.merge(conjunction(left, schema, params), conjunction(right, schema, params))

      {:==, _meta, [left, right]} ->
        case {field(left, schema), field(right, schema)} do
          {{:ok, column}, :error} -> %{column => value(right, params)}
          {:error, {:ok, column}} -> %{column => value(left, params)}
          _neither_or_both -> unsupported!("== between #{Macro.to_string(left)} and #{Macro.to_string(right)}")
        end

      {:is_nil, _meta, [argument]} ->
        case field(argument, schema) do
          {:ok, column} -> %{column => nil}
          :error -> unsupported!("is_nil of #{Macro.to_string(argument)}")
        end

      true ->
        %{}

      other ->
        unsupported!("the where expression #{Macro.to_string(other)}")
    end
  end

  defp field({{:., _meta, [{:&, _source_meta, [0]}, name]}, _call_meta, []}, schema), do: {:ok, column_name(schema, name)}
  defp field({:type, _meta, [inner, _type]}, schema), do: field(inner, schema)
  defp field(_other, _schema), do: :error

  defp column_name(nil, name), do: Atom.to_string(name)
  defp column_name(schema, name), do: Atom.to_string(schema.__schema__(:field_source, name) || name)

  defp value({:^, _meta, [index]}, params), do: Enum.at(params, index)
  defp value({:type, _meta, [inner, _type]}, params), do: value(inner, params)
  defp value(%Ecto.Query.Tagged{value: inner}, params), do: value(inner, params)
  defp value(literal, _params) when :erlang.is_integer(literal) or :erlang.is_binary(literal) or :erlang.is_boolean(literal), do: literal
  defp value(other, _params), do: unsupported!("the value #{Macro.to_string(other)}")

  @doc "One selected row: each select field of the row, decoded for Ecto's loaders."
  def select_row(%Ecto.Query{select: select}, schema, row) do
    Enum.map(select.fields, fn expression ->
      case field(expression, schema) do
        {:ok, column} -> Layout.decode(Map.get(row, column))
        :error -> unsupported!("selecting #{Macro.to_string(expression)}")
      end
    end)
  end

  defp unsupported!(form),
    do: raise(ArgumentError, "Hidama.EctoAdapter does not support #{form} yet (V-Sekai-fire/hidama-netphysd#59)")
end
