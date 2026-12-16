defmodule Hidama.Tuple do
  @moduledoc """
  The store's FDB tuple codec, as `domain/spec/Hidama/Tuple.lean` specifies it.

  Elements are Elixir terms:

    * `{:bytes, binary}` — a byte string (code `0x01`),
    * a binary — a UTF-8 string (code `0x02`),
    * a list — a nested tuple (code `0x05`),
    * an integer in ±(2^64 − 1) (codes `0x0C`–`0x1C`),
    * `{:double, bits}` — an IEEE binary64 bit pattern (code `0x21`), so `-0.0` and every NaN payload
      stay distinct,
    * `true` / `false` (codes `0x27` / `0x26`).

  There is no null, UUID or versionstamp, and `unpack/1` accepts only canonical bytes, so equal
  tuples are equal bytes. `domain/spec/corpus/store-tuple-v1.txt` is the test oracle.
  """

  import Bitwise

  @type element ::
          {:bytes, binary()}
          | binary()
          | [element()]
          | integer()
          | {:double, non_neg_integer()}
          | boolean()

  @integer_limit 18_446_744_073_709_551_615

  @doc "Packs a tuple, or answers `{:error, {:refused, element}}` for an element outside the store."
  @spec pack([element()]) :: {:ok, binary()} | {:error, {:refused, term()}}
  def pack(elements) when :erlang.is_list(elements) do
    elements
    |> Enum.reduce_while({:ok, []}, fn element, {:ok, acc} ->
      case encode_element(element) do
        {:ok, bytes} -> {:cont, {:ok, [acc, bytes]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, iodata} -> {:ok, IO.iodata_to_binary(iodata)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Packs a tuple the caller built from valid elements."
  @spec pack!([element()]) :: binary()
  def pack!(elements) do
    {:ok, bytes} = pack(elements)
    bytes
  end

  @doc "Unpacks canonical bytes, or answers `:error`."
  @spec unpack(binary()) :: {:ok, [element()]} | :error
  def unpack(bytes) when :erlang.is_binary(bytes), do: parse_tuple(bytes, [])

  @doc "The double element of a float."
  @spec double(float()) :: {:double, non_neg_integer()}
  def double(value) when :erlang.is_float(value) do
    <<bits::unsigned-big-64>> = <<value::float-big-64>>
    {:double, bits}
  end

  defp encode_element({:bytes, value}) when :erlang.is_binary(value),
    do: {:ok, [0x01, escape(value), 0x00]}

  defp encode_element(value) when :erlang.is_binary(value) do
    case String.valid?(value) do
      true -> {:ok, [0x02, escape(value), 0x00]}
      false -> {:error, {:refused, value}}
    end
  end

  defp encode_element(elements) when :erlang.is_list(elements) do
    case pack(elements) do
      {:ok, inner} -> {:ok, [0x05, inner, 0x00]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp encode_element(value) when :erlang.is_integer(value) do
    case abs(value) <= @integer_limit do
      true -> {:ok, encode_integer(value)}
      false -> {:error, {:refused, value}}
    end
  end

  defp encode_element({:double, bits})
       when :erlang.is_integer(bits) and bits >= 0 and bits <= @integer_limit,
       do: {:ok, [0x21, <<ordered_double(bits)::unsigned-big-64>>]}

  defp encode_element(false), do: {:ok, [0x26]}
  defp encode_element(true), do: {:ok, [0x27]}
  defp encode_element(other), do: {:error, {:refused, other}}

  defp escape(bytes), do: :binary.replace(bytes, <<0>>, <<0, 0xFF>>, [:global])

  defp encode_integer(0), do: [0x14]

  defp encode_integer(value) do
    width = byte_length(abs(value))

    case value > 0 do
      true -> [0x14 + width, :binary.encode_unsigned(value)]
      false -> [0x14 - width, <<(1 <<< (8 * width)) - 1 + value::unsigned-big-size(width * 8)>>]
    end
  end

  defp byte_length(0), do: 0
  defp byte_length(magnitude), do: 1 + byte_length(magnitude >>> 8)

  defp ordered_double(bits) when bits < 1 <<< 63, do: bits + (1 <<< 63)
  defp ordered_double(bits), do: @integer_limit - bits

  defp double_of_ordered(ordered) when ordered >= 1 <<< 63, do: ordered - (1 <<< 63)
  defp double_of_ordered(ordered), do: @integer_limit - ordered

  defp parse_tuple(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_tuple(bytes, acc) do
    case parse_element(bytes) do
      {:ok, element, rest} -> parse_tuple(rest, [element | acc])
      :error -> :error
    end
  end

  defp parse_element(<<0x01, rest::binary>>) do
    case parse_escaped(rest, []) do
      {:ok, value, after_value} -> {:ok, {:bytes, value}, after_value}
      :error -> :error
    end
  end

  defp parse_element(<<0x02, rest::binary>>) do
    with {:ok, value, after_value} <- parse_escaped(rest, []),
         true <- String.valid?(value) do
      {:ok, value, after_value}
    else
      _invalid -> :error
    end
  end

  defp parse_element(<<0x05, rest::binary>>), do: parse_nested(rest, [])

  defp parse_element(<<code, rest::binary>>) when code >= 0x0C and code <= 0x1C,
    do: parse_integer(code, rest)

  defp parse_element(<<0x21, ordered::unsigned-big-64, rest::binary>>),
    do: {:ok, {:double, double_of_ordered(ordered)}, rest}

  defp parse_element(<<0x26, rest::binary>>), do: {:ok, false, rest}
  defp parse_element(<<0x27, rest::binary>>), do: {:ok, true, rest}
  defp parse_element(_bytes), do: :error

  defp parse_escaped(<<0, 0xFF, rest::binary>>, acc), do: parse_escaped(rest, [acc, 0])
  defp parse_escaped(<<0, rest::binary>>, acc), do: {:ok, IO.iodata_to_binary(acc), rest}
  defp parse_escaped(<<byte, rest::binary>>, acc), do: parse_escaped(rest, [acc, byte])
  defp parse_escaped(<<>>, _acc), do: :error

  # 0x00 0xFF inside a nested tuple is a null, which the store never writes.
  defp parse_nested(<<0, 0xFF, _rest::binary>>, _acc), do: :error
  defp parse_nested(<<0, rest::binary>>, acc), do: {:ok, Enum.reverse(acc), rest}
  defp parse_nested(<<>>, _acc), do: :error

  defp parse_nested(bytes, acc) do
    case parse_element(bytes) do
      {:ok, element, rest} -> parse_nested(rest, [element | acc])
      :error -> :error
    end
  end

  defp parse_integer(0x14, rest), do: {:ok, 0, rest}

  defp parse_integer(code, rest) when code > 0x14 do
    width = code - 0x14
    bits = width * 8

    case rest do
      <<magnitude::unsigned-big-size(^bits), after_value::binary>>
      when magnitude >= 1 <<< (8 * (width - 1)) ->
        {:ok, magnitude, after_value}

      _other ->
        :error
    end
  end

  defp parse_integer(code, rest) do
    width = 0x14 - code
    full = 1 <<< (8 * width)
    bits = width * 8

    case rest do
      <<complement::unsigned-big-size(^bits), after_value::binary>>
      when complement + (1 <<< (8 * (width - 1))) < full ->
        {:ok, -(full - 1 - complement), after_value}

      _other ->
        :error
    end
  end
end
