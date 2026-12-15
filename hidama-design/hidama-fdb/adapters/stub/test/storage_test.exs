defmodule HidamaStub.StorageTest do
  use ExUnit.Case, async: true

  alias Hidama.Tuple
  alias HidamaStub.Storage
  alias HidamaStub.Storage.RocksDB

  @corpus Path.expand("../../../domain/spec/corpus/store-tuple-v1.txt", __DIR__)

  @moduletag :tmp_dir

  setup %{tmp_dir: directory} do
    {:ok, database} = RocksDB.open(Path.join(directory, "db"))
    on_exit(fn -> File.rm_rf(directory) end)
    %{database: database, directory: directory}
  end

  defp keys(rows), do: Enum.map(rows, &elem(&1, 0))

  defp corpus_tuples do
    @corpus
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.flat_map(fn line ->
      case String.split(line, "\t") do
        ["pack", _text, hex] -> [Base.decode16!(hex, case: :lower)]
        ["order", lower, upper] -> [pack_text(lower), pack_text(upper)]
        _other -> []
      end
    end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp pack_text(text), do: Tuple.pack!(Hidama.TupleCorpusText.parse(text))

  test "RocksDB's key order is FDB's order for every packed tuple of the corpus", %{database: database} do
    packed = corpus_tuples()
    assert length(packed) > 50
    :ok = RocksDB.write(database, Enum.map(Enum.shuffle(packed), &{:put, &1, "v"}))
    {:ok, reader} = RocksDB.snapshot(database)
    {:ok, rows, false} = RocksDB.range(reader, Storage.first_greater_or_equal(<<>>), Storage.first_greater_or_equal(<<0xFF>>), 10_000, false)
    assert keys(rows) == Enum.sort(packed)

    # Each order line's tuples come out of RocksDB in the order the corpus states.
    positions = rows |> keys() |> Enum.with_index() |> Map.new()

    for line <- String.split(File.read!(@corpus), "\n"), [_order, lower, upper] <- [String.split(line, "\t")], String.starts_with?(line, "order\t") do
      assert positions[pack_text(lower)] < positions[pack_text(upper)], line
    end
  end

  test "range honours key selectors, limit, reverse and the last-key continuation", %{database: database} do
    keys = for number <- 1..10, do: Tuple.pack!([7, 1, number])
    :ok = RocksDB.write(database, Enum.map(keys, &{:put, &1, "v"}))
    {:ok, reader} = RocksDB.snapshot(database)
    [k1, k2, k3, k4, k5 | _rest] = keys
    k10 = List.last(keys)

    assert {:ok, rows, false} = RocksDB.range(reader, Storage.first_greater_than(k2), Storage.first_greater_or_equal(k5), 100, false)
    assert keys(rows) == [k3, k4]
    assert {:ok, rows, false} = RocksDB.range(reader, Storage.first_greater_or_equal(k2), Storage.first_greater_than(k5), 100, false)
    assert keys(rows) == [k2, k3, k4, k5]
    assert {:ok, rows, false} = RocksDB.range(reader, Storage.last_less_or_equal(k3), Storage.last_less_than(k5), 100, false)
    assert keys(rows) == [k3]
    assert {:ok, rows, true} = RocksDB.range(reader, Storage.first_greater_or_equal(k1), Storage.first_greater_than(k10), 3, true)
    assert keys(rows) == Enum.take(Enum.reverse(keys), 3)
    assert {:ok, rows, true} = RocksDB.range(reader, Storage.first_greater_or_equal(<<>>), Storage.first_greater_or_equal(<<0xFF>>), 4, false)
    assert keys(rows) == Enum.take(keys, 4)
    assert {:ok, rows, false} = RocksDB.range(reader, {k1, false, 12}, Storage.first_greater_or_equal(<<0xFF>>), 4, false)
    assert rows == []
    # Paging by the last key read returns every row once.
    assert keys(Storage.read_prefix(RocksDB, reader, Tuple.pack!([7, 1]), 3)) == keys
  end

  test "a batch is atomic and a snapshot does not see later writes", %{database: database} do
    {:ok, before} = RocksDB.snapshot(database)
    :ok = RocksDB.write(database, [{:put, "a", "1"}, {:put, "b", "2"}, {:delete, "a"}, {:clear_range, "b", "c"}, {:put, "d", "4"}])
    {:ok, reader} = RocksDB.snapshot(database)
    assert RocksDB.get(reader, "a") == :not_found
    assert RocksDB.get(reader, "b") == :not_found
    assert RocksDB.get(reader, "d") == {:ok, "4"}
    assert RocksDB.get(before, "d") == :not_found
  end
end
