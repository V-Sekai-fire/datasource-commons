# The parity ratchet over ratchet.txt.
#
#   elixir ratchet.exs check postgres <results>   the PostgreSQL run must match the recorded target exactly
#   elixir ratchet.exs check hidama <results>     no recorded hidama pass may fail, and the test set is the same
#   elixir ratchet.exs record <postgres results> <hidama results>   rewrites ratchet.txt
#
# A results file is one line per test, "<id>\t<pass|fail|excluded>\t<file:line>", written by
# HidamaParity.Formatter. Run from this directory.

defmodule Ratchet do
  @ratchet Path.expand("ratchet.txt", __DIR__)
  @sql_reason "adapter speaks goals, not SQL (owner, 2026-12-05)"
  # A test whose body sends SQL text: Repo.query, Ecto.Adapters.SQL, fragments, raw DDL strings.
  @sql_pattern ~r/\bquery!?\(|query_many|Ecto\.Adapters\.SQL\b|\bSQL\.|fragment\(|to_sql\(|\bexplain\(|\bexecute\(?\s*["~]|@tag :lock_for_update/

  def main(["check", adapter, results_path]) when adapter in ["postgres", "hidama"] do
    with {:ok, recorded} <- read_ratchet(),
         {:ok, results} <- read_results(results_path) do
      check(adapter, recorded, results)
    end
    |> finish()
  end

  def main(["record", postgres_path, hidama_path]) do
    with {:ok, postgres} <- read_results(postgres_path),
         {:ok, hidama} <- read_results(hidama_path),
         :ok <- same_tests(Map.keys(postgres), Map.keys(hidama)) do
      File.write(@ratchet, render(postgres, hidama))
    end
    |> finish()
  end

  def main(_arguments), do: finish({:error, "usage: elixir ratchet.exs check postgres|hidama <results> | record <postgres> <hidama>"})

  defp finish(:ok), do: IO.puts("ratchet: ok")

  defp finish({:error, message}) do
    IO.puts(:stderr, "ratchet: " <> message)
    System.halt(1)
  end

  defp read_results(path) do
    case File.read(path) do
      {:ok, text} ->
        {:ok,
         text
         |> String.split("\n", trim: true)
         |> Map.new(fn line ->
           [identifier, outcome, location] = String.split(line, "\t")
           {identifier, %{outcome: outcome, location: location}}
         end)}

      {:error, reason} ->
        {:error, "cannot read #{path}: #{inspect(reason)}"}
    end
  end

  defp read_ratchet do
    case File.read(@ratchet) do
      {:ok, text} ->
        tests =
          text
          |> String.split("\n", trim: true)
          |> Enum.flat_map(fn line ->
            case String.split(line, "\t") do
              ["test", postgres, hidama, scope, identifier] ->
                [{identifier, %{postgres: postgres, hidama: hidama, scope: scope}}]

              _header_or_count ->
                []
            end
          end)
          |> Map.new()

        {:ok, tests}

      {:error, reason} ->
        {:error, "no recorded ratchet.txt (#{inspect(reason)}); measure both adapters and record it"}
    end
  end

  defp same_tests(expected, actual) do
    missing = expected -- actual
    extra = actual -- expected

    case {missing, extra} do
      {[], []} -> :ok
      _different -> {:error, "the test set changed; missing #{inspect(Enum.take(missing, 5))}, new #{inspect(Enum.take(extra, 5))}"}
    end
  end

  defp check("postgres", recorded, results) do
    with :ok <- same_tests(Map.keys(recorded), Map.keys(results)) do
      changed = for {identifier, test} <- recorded, results[identifier].outcome != test.postgres, do: identifier

      case changed do
        [] -> report("postgres", results)
        _some -> {:error, "PostgreSQL outcomes differ from the recorded target: #{inspect(Enum.take(changed, 10))}"}
      end
    end
  end

  defp check("hidama", recorded, results) do
    with :ok <- same_tests(Map.keys(recorded), Map.keys(results)) do
      lost = for {identifier, %{hidama: "pass"}} <- recorded, results[identifier].outcome != "pass", do: identifier
      gained = for {identifier, %{hidama: outcome}} <- recorded, outcome != "pass", results[identifier].outcome == "pass", do: identifier

      Enum.each(gained, &IO.puts("now passes, record it: " <> &1))

      case lost do
        [] -> report("hidama", results)
        _some -> {:error, "#{length(lost)} recorded passes now fail: #{inspect(Enum.take(lost, 10))}"}
      end
    end
  end

  defp report(adapter, results) do
    IO.puts("#{adapter}: " <> count_text(Map.values(results), & &1.outcome))
    :ok
  end

  defp count_text(tests, outcome_of) do
    counts = Enum.frequencies_by(tests, outcome_of)
    "pass #{Map.get(counts, "pass", 0)}\tfail #{Map.get(counts, "fail", 0)}\texcluded #{Map.get(counts, "excluded", 0)}"
  end

  defp scope(%{outcome: "pass", location: location}) do
    case Regex.match?(@sql_pattern, test_body(location)) do
      true -> "excluded: " <> @sql_reason
      false -> "in"
    end
  end

  defp scope(_postgres_not_passing), do: "out: postgres does not pass"

  # The lines of one test, from its `test` line to the `end` at the same indentation.
  defp test_body(location) do
    [path, line_text] = String.split(location, ":")
    {line, ""} = Integer.parse(line_text)
    {:ok, text} = File.read(path)
    [first | rest] = text |> String.split("\n") |> Enum.drop(line - 1)
    [indent] = Regex.run(~r/^\s*/, first)
    body = Enum.take_while(rest, &(&1 != indent <> "end"))
    Enum.join([first | body], "\n")
  end

  defp render(postgres, hidama) do
    tests =
      for identifier <- Enum.sort(Map.keys(postgres)) do
        %{postgres: postgres[identifier].outcome, hidama: hidama[identifier].outcome, scope: scope(postgres[identifier])}
        |> Map.put(:identifier, identifier)
      end

    in_scope = Enum.filter(tests, &(&1.scope == "in"))

    [
      "# The parity ratchet of Hidama.EctoAdapter (V-Sekai-fire/hidama-netphysd#59). Written by\n",
      "# `elixir ratchet.exs record`; CI fails when a recorded hidama pass fails, or the PostgreSQL target moves.\n",
      "# Suites: ecto 3.15.0 integration_test/cases and ecto_sql 3.15.0 integration_test/sql, as ecto_sql's\n",
      "# pg all_test.exs loads them. Scope: in = PostgreSQL passes it, so the adapter must; excluded = an\n",
      "# approved exclusion with its reason; out = PostgreSQL does not pass it either.\n",
      "# test <postgres> <hidama> <scope> <id>, separated by tabs.\n",
      "count\tpostgres\t", count_text(tests, & &1.postgres), "\n",
      "count\thidama\t", count_text(tests, & &1.hidama), "\n",
      "count\tin_scope\t#{length(in_scope)}\thidama_pass_in_scope #{Enum.count(in_scope, &(&1.hidama == "pass"))}\n",
      Enum.map(tests, fn test -> ["test\t", test.postgres, "\t", test.hidama, "\t", test.scope, "\t", test.identifier, "\n"] end)
    ]
  end
end

Ratchet.main(System.argv())
