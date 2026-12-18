defmodule Hidama.TupleCorpusTest do
  use ExUnit.Case, async: true

  alias Hidama.Tuple

  @corpus Path.expand("../../../domain/spec/corpus/store-tuple-v1.txt", __DIR__)
  @external_resource @corpus

  def corpus_lines(path) do
    path
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.reject(&String.starts_with?(&1, "#"))
    |> Enum.map(&String.split(&1, "\t"))
  end

  test "every corpus line holds" do
    lines = corpus_lines(@corpus)
    assert length(lines) > 1000

    for line <- lines do
      case line do
        ["pack", text, hex] ->
          tuple = Hidama.TupleCorpusText.parse(text)
          bytes = Base.decode16!(hex, case: :lower)
          assert Tuple.pack(tuple) == {:ok, bytes}, text
          assert Tuple.unpack(bytes) == {:ok, tuple}, hex

        ["order", lower, upper] ->
          assert Tuple.pack!(Hidama.TupleCorpusText.parse(lower)) < Tuple.pack!(Hidama.TupleCorpusText.parse(upper)), lower

        ["reject", hex, name] ->
          assert Tuple.unpack(Base.decode16!(hex, case: :lower)) == :error, name

        ["refuse", text, name] ->
          assert {:error, {:refused, _element}} = Tuple.pack(Hidama.TupleCorpusText.parse(text)), name
      end
    end
  end

  test "a planted wrong byte fails the comparison" do
    assert Tuple.pack(["foo", 1]) != {:ok, <<0x02, "foo", 0x00, 0x15, 0x02>>}
  end
end
