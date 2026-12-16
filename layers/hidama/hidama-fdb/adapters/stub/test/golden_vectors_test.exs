defmodule HidamaStub.GoldenVectorsTest do
  use ExUnit.Case, async: false

  @corpus Path.expand("../../../domain/spec/corpus/wire-v1.txt", __DIR__)
  @external_resource @corpus

  setup_all do
    directory = Path.join(System.tmp_dir!(), "hidama_stub_golden_#{System.unique_integer([:positive])}")
    {:ok, stub} = HidamaStub.start(data_directory: directory)
    on_exit(fn -> File.rm_rf(directory) end)
    {:ok, connection} = Hidama.Connection.start_link(port: stub.port, cacertfile: stub.cacertfile)
    on_exit(fn -> HidamaStub.stop(stub) end)
    %{stub: stub, connection: connection}
  end

  # Groups the corpus into resets and exchanges, each exchange with its expected response bytes.
  defp exchanges do
    @corpus
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.map(&String.split(&1, "\t"))
    |> Enum.reduce([], fn
      ["reset", name], acc -> [{:reset, name} | acc]
      ["request", _text, hex, name], acc -> [{:exchange, name, decode(hex), <<>>} | acc]
      ["raw", hex, name], acc -> [{:exchange, name, decode(hex), <<>>} | acc]
      ["response", _text, hex], [{:exchange, name, request, expected} | acc] -> [{:exchange, name, request, expected <> decode(hex)} | acc]
    end)
    |> Enum.reverse()
  end

  defp decode(hex), do: Base.decode16!(hex, case: :lower)

  test "the stub answers every golden exchange byte for byte", %{stub: stub, connection: connection} do
    steps = exchanges()
    assert Enum.count(steps, &match?({:exchange, _, _, _}, &1)) >= 30

    for step <- steps do
      case step do
        {:reset, _name} ->
          :ok = HidamaStub.Store.reset(stub.store)

        {:exchange, name, request, expected} ->
          {:ok, response} = Hidama.Connection.request_bytes(connection, request)
          assert {name, Hidama.Wire.decode_frames(response)} == {name, Hidama.Wire.decode_frames(expected)}
          assert response == expected, name
      end
    end
  end

  test "disj interleaves: a suspended first branch answers after the second", %{connection: connection, stub: stub} do
    :ok = HidamaStub.Store.reset(stub.store)
    goal = Hidama.Wire.disj([Hidama.Wire.fresh(0, Hidama.Wire.unify([1, 0], [0, 1])), Hidama.Wire.unify([1, 0], [0, 2])])
    {:ok, frames} = Hidama.Connection.request(connection, Hidama.Wire.query(7, 1, goal, [[1, 0]]))
    assert frames == [["answers", [[[0, 2]], [[0, 1]]]], ["done", 0]]
  end
end
