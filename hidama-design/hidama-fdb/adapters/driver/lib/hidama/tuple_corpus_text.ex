defmodule Hidama.TupleCorpusText do
  @moduledoc """
  Reads the element syntax of the store's corpora (`domain/spec/corpus/*.txt`): `(element …)` with
  `b:<hex>` bytes, `s:<hex>` UTF-8 string, `i:<decimal>` integer, `d:<hex>` binary64 bit pattern,
  `false`, `true`, or a nested tuple. The tests of the codec and of the stub's storage read it.
  """

  @spec parse(String.t()) :: [Hidama.Tuple.element()]
  def parse("(" <> rest) do
    {elements, ""} = parse_elements(rest, [])
    elements
  end

  defp parse_elements(")" <> rest, acc), do: {Enum.reverse(acc), rest}
  defp parse_elements(" " <> rest, acc), do: parse_elements(rest, acc)

  defp parse_elements("(" <> rest, acc) do
    {nested, after_nested} = parse_elements(rest, [])
    parse_elements(after_nested, [nested | acc])
  end

  defp parse_elements(text, acc) do
    [token, remainder] = Regex.run(~r/^([^ ()]+)(.*)$/s, text, capture: :all_but_first)
    parse_elements(remainder, [element(token) | acc])
  end

  defp element("b:" <> hex), do: {:bytes, hex_bytes(hex)}
  defp element("s:" <> hex), do: hex_bytes(hex)
  defp element("d:" <> hex), do: {:double, :binary.decode_unsigned(hex_bytes(hex))}
  defp element("false"), do: false
  defp element("true"), do: true

  defp element("i:" <> decimal) do
    {value, ""} = Integer.parse(decimal)
    value
  end

  defp hex_bytes(hex) do
    {:ok, bytes} = Base.decode16(hex, case: :lower)
    bytes
  end
end
