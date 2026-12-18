defmodule HidamaParity.Formatter do
  @moduledoc """
  An ExUnit formatter that writes every test's outcome, one line each, to `PARITY_RESULTS`.
  A test that never ran because its `setup_all` failed is `invalid`, and counts as a failure.
  """

  use GenServer

  @impl GenServer
  def init(_options), do: {:ok, []}

  @impl GenServer
  def handle_cast({:test_finished, %ExUnit.Test{} = test}, results),
    do: {:noreply, [{identifier(test), outcome(test.state), location(test)} | results]}

  def handle_cast({:suite_finished, _times}, results) do
    lines = results |> Enum.sort() |> Enum.map(fn {identifier, outcome, location} -> [identifier, "\t", outcome, "\t", location, "\n"] end)
    path = System.fetch_env!("PARITY_RESULTS")
    :ok = File.mkdir_p(Path.dirname(path))
    :ok = File.write(path, lines)
    {:noreply, results}
  end

  def handle_cast(_event, results), do: {:noreply, results}

  @doc "The stable name of a test: its module and its name."
  def identifier(%ExUnit.Test{module: module, name: name}),
    do: "#{inspect(module)} #{name}" |> String.replace(["\t", "\n"], " ")

  defp location(%ExUnit.Test{tags: tags}), do: "#{Path.relative_to_cwd(to_string(tags[:file]))}:#{tags[:line]}"

  defp outcome(nil), do: "pass"
  defp outcome({:failed, _failures}), do: "fail"
  defp outcome({:invalid, _module}), do: "fail"
  defp outcome({:excluded, _reason}), do: "excluded"
  defp outcome({:skipped, _reason}), do: "excluded"
end
