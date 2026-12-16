defmodule HidamaStub.Storage.RocksDB do
  @moduledoc """
  `HidamaStub.Storage` on RocksDB (hex `rocksdb`, Apache-2.0). TEST DOUBLE ONLY: the real store is
  FoundationDB. RocksDB's default comparator is bytewise, which is FDB's key order for tuple-layer
  keys. A reader is a RocksDB snapshot; a write is one `WriteBatch`, so it is atomic.
  """

  @behaviour HidamaStub.Storage

  @impl true
  def open(directory) do
    with :ok <- File.mkdir_p(directory) do
      :rocksdb.open(String.to_charlist(directory), create_if_missing: true)
    end
  end

  @impl true
  def close(database), do: :rocksdb.close(database)

  @impl true
  def snapshot(database) do
    {:ok, snapshot} = :rocksdb.snapshot(database)
    {:ok, {database, snapshot}}
  end

  @impl true
  def release({_database, snapshot}), do: :rocksdb.release_snapshot(snapshot)

  @impl true
  def get({database, snapshot}, key) do
    case :rocksdb.get(database, key, snapshot: snapshot) do
      {:ok, value} -> {:ok, value}
      :not_found -> :not_found
    end
  end

  @impl true
  def write(database, operations) do
    {:ok, batch} = :rocksdb.batch()

    Enum.each(operations, fn
      {:put, key, value} -> :ok = :rocksdb.batch_put(batch, key, value)
      {:delete, key} -> :ok = :rocksdb.batch_delete(batch, key)
      {:clear_range, begin_key, end_key} -> :ok = :rocksdb.batch_delete_range(batch, begin_key, end_key)
    end)

    result = :rocksdb.write_batch(database, batch, sync: true)
    :ok = :rocksdb.release_batch(batch)
    result
  end

  @impl true
  def range({database, snapshot}, begin_selector, end_selector, limit, reverse) do
    {:ok, iterator} = :rocksdb.iterator(database, snapshot: snapshot)
    begin_position = resolve(iterator, begin_selector)
    end_position = resolve(iterator, end_selector)

    rows =
      case reverse do
        false -> forward(iterator, begin_position, end_position, limit + 1)
        true -> backward(iterator, begin_position, end_position, limit + 1)
      end

    :ok = :rocksdb.iterator_close(iterator)
    {:ok, Enum.take(rows, limit), length(rows) > limit}
  end

  # A position is {:at, key}, :before_first or :after_last.
  defp resolve(iterator, {key, or_equal, offset}) do
    base =
      case {:rocksdb.iterator_move(iterator, {:seek_for_prev, key}), or_equal} do
        {{:ok, ^key, _value}, false} -> step(iterator, :prev)
        {{:ok, found, _value}, _or_equal} -> {:at, found}
        {{:error, :invalid_iterator}, _or_equal} -> :before_first
      end

    move(iterator, base, offset)
  end

  defp move(_iterator, position, 0), do: position
  defp move(_iterator, :after_last, offset) when offset > 0, do: :after_last
  defp move(_iterator, :before_first, offset) when offset < 0, do: :before_first

  defp move(iterator, :before_first, offset), do: move(iterator, step(iterator, :first), offset - 1)
  defp move(iterator, :after_last, offset), do: move(iterator, step(iterator, :last), offset + 1)

  defp move(iterator, {:at, key}, offset) when offset > 0 do
    {:ok, ^key, _value} = :rocksdb.iterator_move(iterator, {:seek, key})
    move(iterator, step(iterator, :next), offset - 1)
  end

  defp move(iterator, {:at, key}, offset) do
    {:ok, ^key, _value} = :rocksdb.iterator_move(iterator, {:seek, key})
    move(iterator, step(iterator, :prev), offset + 1)
  end

  defp step(iterator, action) do
    case {:rocksdb.iterator_move(iterator, action), action} do
      {{:ok, key, _value}, _action} -> {:at, key}
      {{:error, :invalid_iterator}, action} when action in [:next, :last] -> :after_last
      {{:error, :invalid_iterator}, _action} -> :before_first
    end
  end

  defp forward(_iterator, :after_last, _end_position, _count), do: []
  defp forward(_iterator, _begin_position, :before_first, _count), do: []

  defp forward(iterator, begin_position, end_position, count) do
    first =
      case begin_position do
        :before_first -> :rocksdb.iterator_move(iterator, :first)
        {:at, key} -> :rocksdb.iterator_move(iterator, {:seek, key})
      end

    collect(iterator, first, :next, fn key -> below?(key, end_position) end, count)
  end

  defp backward(_iterator, _begin_position, :before_first, _count), do: []
  defp backward(_iterator, :after_last, _end_position, _count), do: []

  defp backward(iterator, begin_position, end_position, count) do
    last =
      case end_position do
        :after_last ->
          :rocksdb.iterator_move(iterator, :last)

        {:at, key} ->
          case :rocksdb.iterator_move(iterator, {:seek_for_prev, key}) do
            {:ok, ^key, _value} -> :rocksdb.iterator_move(iterator, :prev)
            other -> other
          end
      end

    collect(iterator, last, :prev, fn key -> not below?(key, begin_position) end, count)
  end

  defp below?(_key, :after_last), do: true
  defp below?(key, {:at, end_key}), do: key < end_key
  defp below?(_key, :before_first), do: false

  defp collect(_iterator, _current, _direction, _inside, 0), do: []

  defp collect(iterator, current, direction, inside, count) do
    case current do
      {:ok, key, value} ->
        case inside.(key) do
          true -> [{key, value} | collect(iterator, :rocksdb.iterator_move(iterator, direction), direction, inside, count - 1)]
          false -> []
        end

      {:error, :invalid_iterator} ->
        []
    end
  end
end
