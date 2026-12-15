defmodule Hidama.Wire do
  @moduledoc """
  The frames, terms, goals, requests and responses of the logic API over HTTP/3, version 1
  (`docs/design/ecto-wire-v1.md`). The client and the stub server both build and read them here,
  so the two cannot drift apart; `domain/spec/corpus/wire-v1.txt` holds both to the Lean spec.
  """

  alias Hidama.Tuple

  @version 1
  @max_frame 16 * 1024 * 1024

  def version, do: @version
  def path, do: "/hidama/v1"
  def subprotocol, do: "hidama.v1"

  @doc "Frames one packed tuple: a 4-byte big-endian length, then the bytes."
  @spec frame([Tuple.element()]) :: binary()
  def frame(tuple), do: frame_payload(Tuple.pack!(tuple))

  @spec frame_payload(binary()) :: binary()
  def frame_payload(payload), do: <<byte_size(payload)::unsigned-big-32, payload::binary>>

  @doc """
  Splits buffered stream bytes into whole frame payloads and the incomplete rest.
  A length over 16 MiB answers `{:error, :malformed}`.
  """
  @spec split_frames(binary()) :: {:ok, [binary()], binary()} | {:error, :malformed}
  def split_frames(buffer), do: split_frames(buffer, [])

  defp split_frames(<<length::unsigned-big-32, _rest::binary>>, _acc) when length > @max_frame,
    do: {:error, :malformed}

  defp split_frames(<<length::unsigned-big-32, payload::binary-size(length), rest::binary>>, acc),
    do: split_frames(rest, [payload | acc])

  defp split_frames(rest, acc), do: {:ok, Enum.reverse(acc), rest}

  @doc "Decodes every frame of a finished stream; a trailing partial frame is malformed."
  @spec decode_frames(binary()) :: {:ok, [[Tuple.element()]]} | {:error, :malformed}
  def decode_frames(bytes) do
    with {:ok, payloads, <<>>} <- split_frames(bytes),
         {:ok, tuples} <- unpack_all(payloads) do
      {:ok, tuples}
    else
      _malformed -> {:error, :malformed}
    end
  end

  defp unpack_all(payloads) do
    Enum.reduce_while(payloads, {:ok, []}, fn payload, {:ok, acc} ->
      case Tuple.unpack(payload) do
        {:ok, tuple} -> {:cont, {:ok, acc ++ [tuple]}}
        :error -> {:halt, :error}
      end
    end)
  end

  ## Terms

  def atom(element), do: [0, element]
  def variable(level), do: [1, level]
  def pair(car, cdr), do: [2, car, cdr]

  ## Goals

  def unify(left, right), do: ["==", left, right]
  def fresh(count, goal), do: ["fresh", count, goal]
  def conj(goals), do: ["conj" | goals]
  def disj(goals), do: ["disj" | goals]
  def relation(id, keys, values), do: ["relation", id, keys, values]
  def negation(goal), do: ["not", goal]
  def compare(operator, left, right), do: ["compare", operator, left, right]

  ## Requests

  def query(space, variables, goal, projection, options \\ []),
    do: ["query", @version, space, variables, goal, projection, encode_options(options)]

  def resume(continuation), do: ["resume", @version, continuation]

  def commit(space, variables, options, checks, operations),
    do: ["commit", @version, space, variables, encode_options(options), checks, operations]

  def check(kind, goal) when kind in ["none", "some", "reads"], do: [kind, goal]
  def assert(id, keys, values), do: ["assert", id, keys, values]
  def retract(id, keys), do: ["retract", id, keys]
  def retract_prefix(id, key_prefix), do: ["retract_prefix", id, key_prefix]
  def allocate(level, id), do: ["allocate", level, id]

  defp encode_options(options), do: Enum.map(options, fn {name, value} -> [Atom.to_string(name), value] end)

  ## Responses

  def answers(rows), do: ["answers", rows]
  def more(continuation), do: ["more", continuation]
  def done(read_version), do: ["done", read_version]
  def committed(version, allocated), do: ["committed", version, allocated]
  def error(code, detail \\ []), do: ["error", code, detail]
end
