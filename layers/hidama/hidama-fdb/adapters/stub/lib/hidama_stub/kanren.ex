defmodule HidamaStub.Kanren do
  @moduledoc """
  A small microKanren (Hemann and Friedman 2013) with tabling over the stub's store. TEST DOUBLE ONLY:
  the kernel of record is V-Sekai-fire/hidama-netphysd#57's.

  Internal terms are `{:atom, element}`, `{:var, id}` and `{:pair, car, cdr}`. A stream is `[]`, a
  list cell `[state | stream]`, a suspension (a zero-arity function), or `{:error, reason}`, which
  ends every stream it reaches (the workspace does not throw). Suspensions sit at `relation` and
  `fresh`; forcing one costs one unit of fuel.
  """

  alias HidamaStub.Store

  @operators ["<", "<=", ">", ">=", "!="]
  @rule_relation -1

  ## Parsing: wire goals into checked goals with de Bruijn levels.

  @doc """
  Checks a wire goal at `depth` variables in scope, and that every relation it names is catalogued.
  Answers `{:ok, goal}` or `{:error, code, detail}`.
  """
  def parse_goal(goal, depth, catalog_check) do
    case goal do
      ["==", left, right] ->
        with {:ok, left_term} <- parse_term(left, depth),
             {:ok, right_term} <- parse_term(right, depth),
             do: {:ok, {:unify, left_term, right_term}}

      ["fresh", count, body] when :erlang.is_integer(count) and count >= 0 ->
        with {:ok, parsed} <- parse_goal(body, depth + count, catalog_check),
             do: {:ok, {:fresh, count, parsed}}

      ["conj" | goals] ->
        with {:ok, parsed} <- parse_goals(goals, depth, catalog_check), do: {:ok, {:conj, parsed}}

      ["disj" | goals] ->
        with {:ok, parsed} <- parse_goals(goals, depth, catalog_check), do: {:ok, {:disj, parsed}}

      ["relation", id, keys, values]
      when :erlang.is_integer(id) and :erlang.is_list(keys) and :erlang.is_list(values) ->
        with :ok <- catalog_check.(id),
             {:ok, key_terms} <- parse_terms(keys, depth),
             {:ok, value_terms} <- parse_terms(values, depth),
             do: {:ok, {:relation, id, key_terms, value_terms}}

      ["not", body] ->
        with {:ok, parsed} <- parse_goal(body, depth, catalog_check), do: {:ok, {:not, parsed}}

      ["compare", operator, left, right] when operator in @operators ->
        with {:ok, left_term} <- parse_term(left, depth),
             {:ok, right_term} <- parse_term(right, depth),
             do: {:ok, {:compare, operator, left_term, right_term}}

      ["collect", count, template, body, list] when :erlang.is_integer(count) and count >= 0 ->
        with {:ok, template_term} <- parse_term(template, depth + count),
             {:ok, parsed} <- parse_goal(body, depth + count, catalog_check),
             {:ok, list_term} <- parse_term(list, depth),
             do: {:ok, {:collect, count, template_term, parsed, list_term}}

      [tag | _rest] when :erlang.is_binary(tag) and tag not in ["==", "fresh", "conj", "disj", "relation", "not", "compare", "collect"] ->
        {:error, "unsupported", [tag]}

      _malformed ->
        {:error, "malformed", []}
    end
  end

  defp parse_goals(goals, depth, catalog_check) do
    Enum.reduce_while(goals, {:ok, []}, fn goal, {:ok, acc} ->
      case parse_goal(goal, depth, catalog_check) do
        {:ok, parsed} -> {:cont, {:ok, acc ++ [parsed]}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Parses one wire term at `depth` variables in scope."
  def parse_term(term, depth) do
    case term do
      [0, element] -> {:ok, {:atom, element}}
      [1, level] when :erlang.is_integer(level) and level >= 0 and level < depth -> {:ok, {:level, level}}
      [2, car, cdr] ->
        with {:ok, car_term} <- parse_term(car, depth),
             {:ok, cdr_term} <- parse_term(cdr, depth),
             do: {:ok, {:pair, car_term, cdr_term}}

      _malformed ->
        {:error, "malformed", []}
    end
  end

  def parse_terms(terms, depth) when :erlang.is_list(terms) do
    Enum.reduce_while(terms, {:ok, []}, fn term, {:ok, acc} ->
      case parse_term(term, depth) do
        {:ok, parsed} -> {:cont, {:ok, acc ++ [parsed]}}
        error -> {:halt, error}
      end
    end)
  end

  def parse_terms(_terms, _depth), do: {:error, "malformed", []}

  ## Evaluation

  @doc """
  The answers of `goal` with `variables` fresh variables, as a lazy pull: `take(environment, ...)`.
  The environment holds the snapshot, the space, the fuel counter and the read ranges.
  """
  def run(environment, variables, goal) do
    levels = Enum.to_list(0..(variables - 1)//1)
    state = {%{}, variables}
    Process.delete(:hidama_stub_tables)
    Process.delete(:hidama_stub_stratum)
    Process.delete(:hidama_stub_leading)
    evaluate(goal, levels, environment).(state)
  end

  @doc """
  Pulls up to `count` answers (or `:all`) from a stream. Answers `{:ok, states, rest}` or `{:error, reason}`.
  """
  def take(_environment, stream, 0), do: {:ok, [], stream}
  def take(_environment, [], _count), do: {:ok, [], []}

  def take(environment, stream, count) do
    case stream do
      {:error, reason} ->
        {:error, reason}

      [state | rest] ->
        with {:ok, states, remainder} <- take(environment, rest, one_fewer(count)),
             do: {:ok, [state | states], remainder}

      suspension when :erlang.is_function(suspension, 0) ->
        case spend_fuel(environment) do
          :ok -> take(environment, suspension.(), count)
          :exhausted -> {:error, :fuel_exhausted}
        end
    end
  end

  defp one_fewer(:all), do: :all
  defp one_fewer(count), do: count - 1

  defp spend_fuel(%{fuel: counter}) do
    case :counters.get(counter, 1) do
      remaining when remaining > 0 ->
        :counters.sub(counter, 1, 1)
        :ok

      _none ->
        :exhausted
    end
  end

  defp evaluate({:unify, left, right}, levels, _environment) do
    fn {substitution, counter} ->
      case unify(resolve(left, levels), resolve(right, levels), substitution) do
        {:ok, extended} -> [{extended, counter}]
        :fail -> []
      end
    end
  end

  defp evaluate({:fresh, count, body}, levels, environment) do
    fn {substitution, counter} ->
      fn ->
        new_levels = levels ++ Enum.to_list(counter..(counter + count - 1)//1)
        evaluate(body, new_levels, environment).({substitution, counter + count})
      end
    end
  end

  defp evaluate({:conj, []}, _levels, _environment), do: fn state -> [state] end

  defp evaluate({:conj, [first | rest]}, levels, environment) do
    first_goal = evaluate(first, levels, environment)
    rest_goal = evaluate({:conj, rest}, levels, environment)
    fn state -> bind(first_goal.(state), rest_goal) end
  end

  defp evaluate({:disj, []}, _levels, _environment), do: fn _state -> [] end
  defp evaluate({:disj, [only]}, levels, environment), do: evaluate(only, levels, environment)

  defp evaluate({:disj, [first | rest]}, levels, environment) do
    first_goal = evaluate(first, levels, environment)
    rest_goal = evaluate({:disj, rest}, levels, environment)
    fn state -> mplus(first_goal.(state), rest_goal.(state)) end
  end

  defp evaluate({:relation, id, keys, values}, levels, environment) do
    fn {substitution, counter} ->
      fn ->
        arguments = Enum.map(keys ++ values, &walk_deep(resolve(&1, levels), substitution))

        case Store.read_prefix(environment, @rule_relation, [id]) do
          [] ->
            facts(environment, id, length(keys), arguments, substitution, counter)

          _clauses ->
            case tabled_answers(environment, id, length(keys), arguments) do
              {:ok, answers} ->
                Enum.flat_map(answers, fn answer ->
                  case unify_all(arguments, answer, substitution) do
                    {:ok, extended} -> [{extended, counter}]
                    :fail -> []
                  end
                end)

              {:error, reason} ->
                {:error, reason}
            end
        end
      end
    end
  end

  defp evaluate({:clause, variables, head, arguments, body}, _levels, environment) do
    fn {substitution, counter} ->
      clause_levels = Enum.to_list(counter..(counter + variables - 1)//1)
      bound = Enum.zip_with(head, arguments, fn head_term, argument -> {:unify, head_term, {:term, argument}} end)
      evaluate({:conj, bound ++ [body]}, clause_levels, environment).({substitution, counter + variables})
    end
  end

  defp evaluate({:collect, count, template, body, list}, levels, environment) do
    fn {substitution, counter} ->
      inner_levels = levels ++ Enum.to_list(counter..(counter + count - 1)//1)

      case in_stratum(fn -> take(environment, evaluate(body, inner_levels, environment).({substitution, counter + count}), :all) end) do
        {:ok, answers, _rest} ->
          items = Enum.map(answers, fn {answer_substitution, _counter} -> walk_deep(resolve(template, inner_levels), answer_substitution) end)
          collected = Enum.reduce(Enum.reverse(items), {:atom, []}, fn item, tail -> {:pair, item, tail} end)
          next_counter = Enum.reduce(answers, counter + count, fn {_substitution, answer_counter}, acc -> max(acc, answer_counter) end)

          case unify(resolve(list, levels), collected, substitution) do
            {:ok, extended} -> [{extended, next_counter}]
            :fail -> []
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp evaluate({:not, body}, levels, environment) do
    body_goal = evaluate(body, levels, environment)

    fn state ->
      case in_stratum(fn -> take(environment, body_goal.(state), 1) end) do
        {:ok, [], _rest} -> [state]
        {:ok, [_answer], _rest} -> []
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp evaluate({:compare, operator, left, right}, levels, _environment) do
    fn {substitution, _counter} = state ->
      case {walk(resolve(left, levels), substitution), walk(resolve(right, levels), substitution)} do
        {{:atom, left_element}, {:atom, right_element}} ->
          case compare_atoms(operator, Hidama.Tuple.pack!([left_element]), Hidama.Tuple.pack!([right_element])) do
            true -> [state]
            false -> []
          end

        _not_ground ->
          {:error, :instantiation}
      end
    end
  end

  @doc "A stored rule row as a clause goal over the call's arguments."
  def clause_goal({[_relation, _clause], [variables, head, body]}, arguments) do
    {:ok, head_terms} = parse_terms(head, variables)
    {:ok, body_goal} = parse_goal(body, variables, fn _relation -> :ok end)
    {:clause, variables, head_terms, arguments, body_goal}
  end

  @doc "Whether a rule row's value `(variables, head, body)` parses at depth `variables`."
  def valid_rule?([variables, head, body]) when :erlang.is_integer(variables) and variables >= 0,
    do: match?({:ok, _terms}, parse_terms(head, variables)) and match?({:ok, _goal}, parse_goal(body, variables, fn _relation -> :ok end))

  def valid_rule?(_value), do: false

  # The stored rows of `id` that unify with the arguments, in key order.
  defp facts(environment, id, key_count, arguments, substitution, counter) do
    {key_terms, value_terms} = Enum.split(arguments, key_count)
    rows = Store.read_prefix(environment, id, ground_prefix(Enum.map(key_terms, &walk(&1, substitution))))

    Enum.flat_map(rows, fn {row_keys, row_values} ->
      with true <- length(row_keys) == length(key_terms) and length(row_values) == length(value_terms),
           {:ok, extended} <- unify_all(arguments, Enum.map(row_keys ++ row_values, &{:atom, &1}), substitution) do
        [{extended, counter}]
      else
        _no_match -> []
      end
    end)
  end

  # One pass over a relation's facts and clauses, with no table: what saturation repeats.
  defp derivations(environment, id, key_count, arguments, substitution, counter) do
    clauses = Enum.map(Store.read_prefix(environment, @rule_relation, [id]), &clause_goal(&1, arguments))
    mplus(facts(environment, id, key_count, arguments, substitution, counter), evaluate({:disj, clauses}, [], environment).({substitution, counter}))
  end

  ## Tabling (ecto-wire-v1.md, "Tabling"). The tables live for one evaluation, in this process.

  defp tabled_answers(environment, id, key_count, arguments) do
    {wire, _names} = Enum.map_reduce(arguments, %{}, &to_wire/2)
    variant = {id, Hidama.Tuple.pack!(wire)}
    stratum = Process.get(:hidama_stub_stratum, 0)

    case Map.fetch(tables(), variant) do
      {:ok, %{status: :complete} = entry} ->
        {:ok, ordered(entry)}

      {:ok, %{stratum: ^stratum} = entry} ->
        {:ok, ordered(entry)}

      {:ok, _in_progress_outside} ->
        {:error, :unstratified}

      :error ->
        put_entry(variant, %{status: :in_progress, stratum: stratum, id: id, key_count: key_count, wire: wire, answers: %{}})
        lead(environment, variant, stratum)
    end
  end

  # The first call of a variant in a stratum saturates the stratum; later calls read the tables.
  defp lead(environment, variant, stratum) do
    leading = Process.get(:hidama_stub_leading, MapSet.new())

    case MapSet.member?(leading, stratum) do
      true ->
        {:ok, []}

      false ->
        Process.put(:hidama_stub_leading, MapSet.put(leading, stratum))
        result = saturate(environment, stratum)
        Process.put(:hidama_stub_leading, MapSet.delete(Process.get(:hidama_stub_leading), stratum))

        case result do
          :ok ->
            {:ok, ordered(Map.fetch!(tables(), variant))}

          {:error, reason} ->
            Process.put(:hidama_stub_tables, Map.reject(tables(), fn {_variant, entry} -> in_progress?(entry, stratum) end))
            {:error, reason}
        end
    end
  end

  defp saturate(environment, stratum) do
    before = sizes(stratum)

    result =
      Enum.reduce_while(Enum.sort(Map.keys(before)), :ok, fn variant, :ok ->
        case derive(environment, variant) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)

    case {result, sizes(stratum)} do
      {:ok, ^before} ->
        completed = Map.new(tables(), fn {variant, entry} -> {variant, complete(entry, stratum)} end)
        Process.put(:hidama_stub_tables, completed)
        :ok

      {:ok, _grown} ->
        saturate(environment, stratum)

      {error, _sizes} ->
        error
    end
  end

  defp derive(environment, variant) do
    entry = Map.fetch!(tables(), variant)
    {terms, count} = from_wire(entry.wire)
    stream = derivations(environment, entry.id, entry.key_count, terms, %{}, count)

    with {:ok, states} <- take_all(environment, stream),
         {:ok, found} <- ground_answers(states, terms) do
      put_entry(variant, %{Map.fetch!(tables(), variant) | answers: Map.merge(Map.fetch!(tables(), variant).answers, found)})
      :ok
    end
  end

  defp take_all(environment, stream) do
    with {:ok, states, _rest} <- take(environment, stream, :all), do: {:ok, states}
  end

  defp ground_answers(states, terms) do
    Enum.reduce_while(states, {:ok, %{}}, fn {substitution, _counter}, {:ok, found} ->
      answer = Enum.map(terms, &walk_deep(&1, substitution))

      case Enum.all?(answer, &ground?/1) do
        true ->
          {wire, _names} = Enum.map_reduce(answer, %{}, &to_wire/2)
          {:cont, {:ok, Map.put(found, Hidama.Tuple.pack!(wire), answer)}}

        false ->
          {:halt, {:error, :instantiation}}
      end
    end)
  end

  defp ground?({:atom, _element}), do: true
  defp ground?({:pair, car, cdr}), do: ground?(car) and ground?(cdr)
  defp ground?({:var, _id}), do: false

  defp tables, do: Process.get(:hidama_stub_tables, %{})
  defp put_entry(variant, entry), do: Process.put(:hidama_stub_tables, Map.put(tables(), variant, entry))

  defp in_progress?(%{status: :in_progress, stratum: stratum}, stratum), do: true
  defp in_progress?(_entry, _stratum), do: false

  defp complete(entry, stratum) do
    case in_progress?(entry, stratum) do
      true -> %{entry | status: :complete}
      false -> entry
    end
  end

  defp sizes(stratum) do
    for {variant, entry} <- tables(), in_progress?(entry, stratum), into: %{}, do: {variant, map_size(entry.answers)}
  end

  # Tuple order of the packed argument tuple: pinned, whatever the derivation order.
  defp ordered(entry), do: entry.answers |> Enum.sort() |> Enum.map(fn {_packed, answer} -> answer end)

  # The body of a not or a collect needs complete answers, so it is a stratum of its own.
  defp in_stratum(evaluation) do
    stratum = Process.get(:hidama_stub_stratum, 0)
    Process.put(:hidama_stub_stratum, stratum + 1)
    result = evaluation.()
    Process.put(:hidama_stub_stratum, stratum)
    result
  end

  defp from_wire(wire_terms) do
    terms = Enum.map(wire_terms, &term_of_wire/1)
    {terms, wire_terms |> Enum.map(&highest_variable/1) |> Enum.max(fn -> -1 end) |> Kernel.+(1)}
  end

  defp term_of_wire([0, element]), do: {:atom, element}
  defp term_of_wire([1, index]), do: {:var, index}
  defp term_of_wire([2, car, cdr]), do: {:pair, term_of_wire(car), term_of_wire(cdr)}

  defp highest_variable([1, index]), do: index
  defp highest_variable([2, car, cdr]), do: max(highest_variable(car), highest_variable(cdr))
  defp highest_variable(_atom), do: -1

  defp compare_atoms("<", left, right), do: left < right
  defp compare_atoms("<=", left, right), do: left <= right
  defp compare_atoms(">", left, right), do: left > right
  defp compare_atoms(">=", left, right), do: left >= right
  defp compare_atoms("!=", left, right), do: left != right

  # mplus swaps when its first stream is immature: this is the interleaving.
  defp mplus([], second), do: second
  defp mplus({:error, reason}, _second), do: {:error, reason}
  defp mplus([state | rest], second), do: [state | mplus(rest, second)]
  defp mplus(suspension, second) when :erlang.is_function(suspension, 0), do: fn -> mplus(second, suspension.()) end

  defp bind([], _goal), do: []
  defp bind({:error, reason}, _goal), do: {:error, reason}
  defp bind([state | rest], goal), do: mplus(goal.(state), bind(rest, goal))
  defp bind(suspension, goal) when :erlang.is_function(suspension, 0), do: fn -> bind(suspension.(), goal) end

  defp ground_prefix([{:atom, element} | rest]), do: [element | ground_prefix(rest)]
  defp ground_prefix(_rest), do: []

  def resolve({:level, level}, levels), do: {:var, Enum.at(levels, level)}
  def resolve({:term, term}, _levels), do: term
  def resolve({:pair, car, cdr}, levels), do: {:pair, resolve(car, levels), resolve(cdr, levels)}
  def resolve(term, _levels), do: term

  def walk({:var, _id} = variable, substitution) do
    case Map.fetch(substitution, variable) do
      {:ok, bound} -> walk(bound, substitution)
      :error -> variable
    end
  end

  def walk(term, _substitution), do: term

  def walk_deep(term, substitution) do
    case walk(term, substitution) do
      {:pair, car, cdr} -> {:pair, walk_deep(car, substitution), walk_deep(cdr, substitution)}
      other -> other
    end
  end

  defp unify(left, right, substitution) do
    case {walk(left, substitution), walk(right, substitution)} do
      {same, same} -> {:ok, substitution}
      {{:var, _id} = variable, other} -> {:ok, Map.put(substitution, variable, other)}
      {other, {:var, _id} = variable} -> {:ok, Map.put(substitution, variable, other)}
      {{:pair, left_car, left_cdr}, {:pair, right_car, right_cdr}} -> unify_all([left_car, left_cdr], [right_car, right_cdr], substitution)
      {{:atom, left_element}, {:atom, right_element}} -> atoms_equal(left_element, right_element, substitution)
      _different -> :fail
    end
  end

  # Atoms are equal when their packed bytes are, so 1 and 1.0 never unify.
  defp atoms_equal(left, right, substitution) do
    case Hidama.Tuple.pack!([left]) == Hidama.Tuple.pack!([right]) do
      true -> {:ok, substitution}
      false -> :fail
    end
  end

  defp unify_all([], [], substitution), do: {:ok, substitution}

  defp unify_all([left | lefts], [right | rights], substitution) do
    case unify(left, right, substitution) do
      {:ok, extended} -> unify_all(lefts, rights, extended)
      :fail -> :fail
    end
  end

  @doc "Reifies projection terms: unbound variables become `(1, k)` in order of first appearance."
  def reify(projection, levels_count, {substitution, _counter}) do
    levels = Enum.to_list(0..(levels_count - 1)//1)
    terms = Enum.map(projection, &walk_deep(resolve(&1, levels), substitution))

    {wire_terms, _names} =
      Enum.map_reduce(terms, %{}, fn term, names -> to_wire(term, names) end)

    wire_terms
  end

  defp to_wire({:atom, element}, names), do: {[0, element], names}

  defp to_wire({:var, _id} = variable, names) do
    case Map.fetch(names, variable) do
      {:ok, index} -> {[1, index], names}
      :error -> {[1, map_size(names)], Map.put(names, variable, map_size(names))}
    end
  end

  defp to_wire({:pair, car, cdr}, names) do
    {car_wire, after_car} = to_wire(car, names)
    {cdr_wire, after_cdr} = to_wire(cdr, after_car)
    {[2, car_wire, cdr_wire], after_cdr}
  end
end
