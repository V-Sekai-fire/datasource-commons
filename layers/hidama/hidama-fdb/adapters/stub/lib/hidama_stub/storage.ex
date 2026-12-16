defmodule HidamaStub.Storage do
  @moduledoc """
  The ordered key-value storage under the stub's store. TEST DOUBLE ONLY: the real store is
  FoundationDB; this behaviour is the part of FDB's client API the stub needs.

  Keys and values are FDB tuple-layer bytes, so plain bytewise key order is FDB's key order. Range
  reads take FDB key selectors, a limit and a direction, and a write is one atomic batch.
  """

  @typedoc "FDB's key selector: the last key below `key` (or at it, with `or_equal`), moved `offset` keys on."
  @type selector :: {key :: binary(), or_equal :: boolean(), offset :: integer()}
  @type operation :: {:put, binary(), binary()} | {:delete, binary()} | {:clear_range, binary(), binary()}

  @callback open(Path.t()) :: {:ok, term()} | {:error, term()}
  @callback close(term()) :: :ok
  @callback snapshot(term()) :: {:ok, term()}
  @callback release(term()) :: :ok
  @callback get(reader :: term(), binary()) :: {:ok, binary()} | :not_found
  @callback range(reader :: term(), selector(), selector(), limit :: pos_integer(), reverse :: boolean()) ::
              {:ok, [{binary(), binary()}], more :: boolean()}
  @callback write(term(), [operation()]) :: :ok | {:error, term()}

  def first_greater_or_equal(key), do: {key, false, 1}
  def first_greater_than(key), do: {key, true, 1}
  def last_less_than(key), do: {key, false, 0}
  def last_less_or_equal(key), do: {key, true, 0}

  @doc "Every row whose key starts with `prefix`, read in pages of `page` rows with continuations."
  def read_prefix(module, reader, prefix, page \\ 1000) do
    read_pages(module, reader, first_greater_or_equal(prefix), first_greater_or_equal(prefix <> <<0xFF>>), page, [])
  end

  defp read_pages(module, reader, begin_selector, end_selector, page, acc) do
    {:ok, rows, more} = module.range(reader, begin_selector, end_selector, page, false)

    case {more, List.last(rows)} do
      {true, {last_key, _value}} ->
        # The continuation is the last key read.
        read_pages(module, reader, first_greater_than(last_key), end_selector, page, [acc, rows])

      _finished ->
        List.flatten([acc, rows])
    end
  end
end
