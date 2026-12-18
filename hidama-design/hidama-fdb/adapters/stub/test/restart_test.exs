defmodule HidamaStub.RestartTest do
  use ExUnit.Case, async: true

  alias Hidama.{Connection, Wire}

  @moduletag :tmp_dir

  test "rows and the version persist when the stub restarts on the same data directory", %{tmp_dir: directory} do
    on_exit(fn -> File.rm_rf(directory) end)
    data_directory = Path.join(directory, "data")
    schema = Wire.assert(0, [Wire.atom(1), Wire.atom(0)], [Wire.atom("greeting"), Wire.atom([["id", 20]]), Wire.atom([["count", 20]])])
    scan = Wire.query(7, 2, Wire.relation(1, [Wire.variable(0)], [Wire.variable(1)]), [Wire.variable(0), Wire.variable(1)])

    {:ok, first} = HidamaStub.start(data_directory: data_directory)
    {:ok, connection} = Connection.start_link(port: first.port, cacertfile: first.cacertfile)
    assert {:ok, [["committed", 1, []]]} = Connection.request(connection, Wire.commit(7, 0, [], [], [schema]))
    assert {:ok, [["committed", 2, []]]} = Connection.request(connection, Wire.commit(7, 0, [], [], [Wire.assert(1, [Wire.atom(5)], [Wire.atom(55)])]))
    GenServer.stop(connection)
    HidamaStub.stop(first)

    {:ok, second} = HidamaStub.start(data_directory: data_directory)
    on_exit(fn -> HidamaStub.stop(second) end)
    {:ok, connection} = Connection.start_link(port: second.port, cacertfile: second.cacertfile)
    assert {:ok, [["answers", [[[0, 5], [0, 55]]]], ["done", 2]]} = Connection.request(connection, scan)
    # A version from before the restart has no snapshot any more.
    assert {:ok, [["error", "transaction_too_old", []]]} = Connection.request(connection, Wire.query(7, 0, Wire.conj([]), [], read_version: 1))
    assert {:ok, [["committed", 3, []]]} = Connection.request(connection, Wire.commit(7, 0, [], [], [Wire.retract(1, [Wire.atom(5)])]))
  end
end
