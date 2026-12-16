defmodule HidamaStub.Requests do
  @moduledoc """
  Answers one request frame with its response frames (`docs/design/ecto-wire-v1.md`).
  TEST DOUBLE ONLY.
  """

  alias Hidama.{Tuple, Wire}
  alias HidamaStub.{Kanren, Store}

  @default_limit 1000

  @doc "Answers the payload of one request frame with a list of response tuples."
  def answer(store, payload) do
    case Tuple.unpack(payload) do
      {:ok, request} -> dispatch(store, request)
      :error -> [Wire.error("malformed")]
    end
  end

  defp dispatch(store, [kind, version | rest]) when :erlang.is_binary(kind) and :erlang.is_integer(version) do
    case {version, kind} do
      {1, "query"} -> query(store, rest)
      {1, "resume"} -> resume(store, rest)
      {1, "commit"} -> commit(store, rest)
      {1, other} -> [Wire.error("unsupported", [other])]
      {_unknown, _kind} -> [Wire.error("unsupported_version", [Wire.version()])]
    end
  end

  defp dispatch(_store, _request), do: [Wire.error("malformed")]

  defp query(store, [space, variables, goal, projection, options] = fields)
       when :erlang.is_integer(space) and space >= 0 and :erlang.is_integer(variables) and variables >= 0 and
              :erlang.is_list(projection) and :erlang.is_list(options) do
    with {:ok, parsed_options} <- parse_options(options),
         {:ok, read_version, view} <- Store.snapshot(store, Keyword.get(parsed_options, :read_version, :latest)),
         {:ok, parsed_goal} <- Kanren.parse_goal(goal, variables, &catalog_check(view, space, &1)),
         {:ok, parsed_projection} <- Kanren.parse_terms(projection, variables) do
      page(view, space, variables, parsed_goal, parsed_projection, parsed_options, read_version, 0, ["query", 1 | fields])
    else
      {:error, code, detail} -> [Wire.error(code, detail)]
    end
  end

  defp query(_store, _fields), do: [Wire.error("malformed")]

  defp resume(store, [[[_query, 1 | fields] = request, read_version, sent]])
       when :erlang.is_integer(read_version) and :erlang.is_integer(sent) and sent >= 0 do
    with [space, variables, goal, projection, options] <- fields,
         {:ok, parsed_options} <- parse_options(options),
         {:ok, ^read_version, view} <- Store.snapshot(store, read_version),
         {:ok, parsed_goal} <- Kanren.parse_goal(goal, variables, &catalog_check(view, space, &1)),
         {:ok, parsed_projection} <- Kanren.parse_terms(projection, variables) do
      page(view, space, variables, parsed_goal, parsed_projection, parsed_options, read_version, sent, request)
    else
      {:error, code, detail} -> [Wire.error(code, detail)]
      _malformed -> [Wire.error("malformed")]
    end
  end

  defp resume(_store, _fields), do: [Wire.error("malformed")]

  # One page: skip the dropped and the sent answers, take up to the page size within `take`, and
  # peek one more to choose more or done.
  defp page(view, space, variables, goal, projection, options, read_version, sent, request) do
    remaining = Keyword.get(options, :take, :all)
    limit = page_size(Keyword.get(options, :limit, @default_limit), remaining, sent)
    environment = Store.environment(view, space, options)
    stream = Kanren.run(environment, variables, goal)

    with {:ok, _skipped, after_skipped} <- Kanren.take(environment, stream, Keyword.get(options, :drop, 0) + sent),
         {:ok, states, after_page} <- Kanren.take(environment, after_skipped, limit),
         {:ok, peeked, _rest} <- peek(environment, after_page, remaining, sent + length(states)) do
      rows = Enum.map(states, &Kanren.reify(projection, variables, &1))
      answers =
        case rows do
          [] -> []
          _some -> [Wire.answers(rows)]
        end

      terminal =
        case peeked do
          [] -> Wire.done(read_version)
          [_next] -> Wire.more([request, read_version, sent + length(states)])
        end

      answers ++ [terminal]
    else
      {:error, reason} -> [Wire.error(Atom.to_string(reason))]
    end
  end

  defp page_size(limit, :all, _sent), do: limit
  defp page_size(limit, take, sent), do: min(limit, take - sent)

  # Once `take` answers are out the query is done, whatever the goal still holds.
  defp peek(_environment, _stream, take, delivered) when take != :all and delivered >= take, do: {:ok, [], []}
  defp peek(environment, stream, _take, _delivered), do: Kanren.take(environment, stream, 1)

  defp commit(store, [space, variables, options, checks, operations])
       when :erlang.is_integer(space) and space >= 0 and :erlang.is_integer(variables) and variables >= 0 and
              :erlang.is_list(checks) and :erlang.is_list(operations) do
    with {:ok, parsed_options} <- parse_options(options),
         {:ok, _version, view} <- Store.snapshot(store, :latest),
         {:ok, parsed_checks} <- parse_list(checks, &parse_check(&1, view, space)),
         {:ok, parsed_operations} <- parse_list(operations, &parse_operation(&1, variables)),
         {:ok, version, allocated} <- Store.commit(store, {space, variables, parsed_options, parsed_checks, parsed_operations}) do
      [Wire.committed(version, allocated)]
    else
      {:error, code, detail} -> [Wire.error(code, detail)]
    end
  end

  defp commit(_store, _fields), do: [Wire.error("malformed")]

  defp parse_check([kind, goal], view, space) when kind in ["none", "some", "reads"] do
    with {:ok, parsed} <- Kanren.parse_goal(goal, 0, &catalog_check(view, space, &1)), do: {:ok, {kind, parsed}}
  end

  defp parse_check([kind | _rest], _view, _space) when :erlang.is_binary(kind), do: {:error, "unsupported", [kind]}
  defp parse_check(_check, _view, _space), do: {:error, "malformed", []}

  defp parse_operation(operation, variables) do
    case operation do
      ["assert", relation, keys, values] when :erlang.is_integer(relation) ->
        with {:ok, key_terms} <- Kanren.parse_terms(keys, variables),
             {:ok, value_terms} <- Kanren.parse_terms(values, variables),
             do: {:ok, {:assert, relation, key_terms, value_terms}}

      ["retract", relation, keys] when :erlang.is_integer(relation) ->
        with {:ok, key_terms} <- Kanren.parse_terms(keys, variables), do: {:ok, {:retract, relation, key_terms}}

      ["retract_prefix", relation, keys] when :erlang.is_integer(relation) ->
        with {:ok, key_terms} <- Kanren.parse_terms(keys, variables),
             do: {:ok, {:retract_prefix, relation, key_terms}}

      ["allocate", level, relation]
      when :erlang.is_integer(level) and level >= 0 and level < variables and :erlang.is_integer(relation) ->
        {:ok, {:allocate, level, relation}}

      [tag | _rest] when :erlang.is_binary(tag) and tag not in ["assert", "retract", "retract_prefix", "allocate"] ->
        {:error, "unsupported", [tag]}

      _malformed ->
        {:error, "malformed", []}
    end
  end

  defp parse_list(items, parser) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case parser.(item) do
        {:ok, parsed} -> {:cont, {:ok, acc ++ [parsed]}}
        error -> {:halt, error}
      end
    end)
  end

  defp parse_options(options) do
    parse_list(options, fn
      ["limit", value] when :erlang.is_integer(value) and value > 0 -> {:ok, {:limit, value}}
      ["fuel", value] when :erlang.is_integer(value) and value >= 0 -> {:ok, {:fuel, value}}
      ["drop", value] when :erlang.is_integer(value) and value >= 0 -> {:ok, {:drop, value}}
      ["take", value] when :erlang.is_integer(value) and value >= 0 -> {:ok, {:take, value}}
      ["read_version", value] when :erlang.is_integer(value) and value >= 0 -> {:ok, {:read_version, value}}
      [name, _value] when :erlang.is_binary(name) -> {:error, "unsupported", [name]}
      _malformed -> {:error, "malformed", []}
    end)
  end

  defp catalog_check(view, space, relation) do
    case Store.catalogued?(view, space, relation) do
      true -> :ok
      false -> {:error, "unknown_relation", [relation]}
    end
  end
end
