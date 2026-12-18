defmodule HidamaStub.View do
  @moduledoc """
  A read view of the stub's store: one storage snapshot, and during a commit the commit's own
  pending writes on top of it, so later operations of a commit see earlier ones (FDB's
  read-your-writes). TEST DOUBLE ONLY.
  """

  alias Hidama.Tuple
  alias HidamaStub.Storage

  defstruct [:storage, :reader, writes: %{}, cleared: []]

  def new(storage, reader), do: %__MODULE__{storage: storage, reader: reader}

  @doc "Every `{key, value}` whose key starts with `prefix`, in key order."
  def read_prefix(%__MODULE__{} = view, prefix) do
    stored =
      Storage.read_prefix(view.storage, view.reader, prefix)
      |> Enum.reject(fn {key, _value} -> cleared?(view, key) or Map.has_key?(view.writes, key) end)

    pending =
      for {key, value} <- view.writes, value != :deleted, String.starts_with?(key, prefix), do: {key, value}

    Enum.sort(stored ++ pending)
  end

  @doc "The rows of `relation` in `space` whose key columns start with `key_prefix`, decoded."
  def rows(view, space, relation, key_prefix) do
    view
    |> read_prefix(Tuple.pack!([space, relation | key_prefix]))
    |> Enum.map(fn {key, value} ->
      {:ok, [_space, _relation | key_columns]} = Tuple.unpack(key)
      {:ok, [_version | value_columns]} = Tuple.unpack(value)
      {key_columns, value_columns}
    end)
  end

  def put(view, key, value), do: %{view | writes: Map.put(view.writes, key, value)}
  def delete(view, key), do: %{view | writes: Map.put(view.writes, key, :deleted)}

  def clear_prefix(view, prefix) do
    writes = Map.reject(view.writes, fn {key, _value} -> String.starts_with?(key, prefix) end)
    %{view | writes: writes, cleared: [prefix | view.cleared]}
  end

  defp cleared?(view, key), do: Enum.any?(view.cleared, &String.starts_with?(key, &1))

  @doc "The view's pending writes as storage operations, clears first."
  def operations(view) do
    clears = Enum.map(Enum.reverse(view.cleared), &{:clear_range, &1, &1 <> <<0xFF>>})

    writes =
      Enum.map(view.writes, fn
        {key, :deleted} -> {:delete, key}
        {key, value} -> {:put, key, value}
      end)

    clears ++ writes
  end
end
