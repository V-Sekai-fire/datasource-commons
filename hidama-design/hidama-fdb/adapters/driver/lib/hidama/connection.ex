defmodule Hidama.Connection do
  @moduledoc """
  One WebTransport session to a hidama server, over HTTP/3 with the pure-Erlang `webtransport`
  and `quic` packages (Apache-2.0).

  The session's events arrive at the process that connected, so this process owns the session and
  routes each stream's bytes back to the caller that opened it. Every request is its own
  bidirectional stream (`docs/design/ecto-wire-v1.md`), so a slow query never blocks another.
  """

  use GenServer

  alias Hidama.Wire

  @type option ::
          {:host, String.t()}
          | {:port, :inet.port_number()}
          | {:cacertfile, Path.t()}
          | {:verify, :verify_peer | :verify_none}
          | {:timeout, timeout()}
          | {:name, GenServer.name()}

  @spec start_link([option()]) :: GenServer.on_start()
  def start_link(options) do
    case Keyword.fetch(options, :name) do
      {:ok, name} -> GenServer.start_link(__MODULE__, options, name: name)
      :error -> GenServer.start_link(__MODULE__, options)
    end
  end

  @doc "Sends one request tuple and answers its decoded response frames."
  @spec request(GenServer.server(), [Hidama.Tuple.element()], timeout()) ::
          {:ok, [[Hidama.Tuple.element()]]} | {:error, term()}
  def request(connection, tuple, timeout \\ 30_000) do
    with {:ok, bytes} <- request_bytes(connection, Wire.frame(tuple), timeout) do
      Wire.decode_frames(bytes)
    end
  end

  @doc "Writes raw bytes on a new stream, then FIN, and answers every byte the server sent back."
  @spec request_bytes(GenServer.server(), binary(), timeout()) :: {:ok, binary()} | {:error, term()}
  def request_bytes(connection, bytes, timeout \\ 30_000),
    do: GenServer.call(connection, {:request, bytes}, timeout)

  @impl GenServer
  def init(options) do
    host = options |> Keyword.get(:host, "localhost") |> String.to_charlist()
    port = Keyword.fetch!(options, :port)

    connect_options =
      %{
        transport: :h3,
        verify: Keyword.get(options, :verify, :verify_peer),
        protocols: [Wire.subprotocol()],
        timeout: Keyword.get(options, :timeout, 10_000)
      }
      |> put_present(:cacertfile, options |> Keyword.get(:cacertfile) |> charlist_or_nil())

    state = %{session: nil, streams: %{}, endpoint: {host, port, connect_options}}

    case connect(state) do
      {:ok, connected} -> {:ok, connected}
      {:error, reason} -> {:stop, {:connect_failed, reason}}
    end
  end

  defp connect(%{session: nil, endpoint: {host, port, connect_options}} = state) do
    with {:ok, session} <- :webtransport.connect(host, port, Wire.path(), connect_options),
         do: {:ok, %{state | session: session}}
  end

  defp connect(state), do: {:ok, state}

  @impl GenServer
  def handle_call({:request, bytes}, from, state) do
    with {:ok, state} <- connect(state),
         {:ok, stream} <- :webtransport.open_stream(state.session, :bidi),
         :ok <- :webtransport.send(state.session, stream, bytes, :fin) do
      {:noreply, put_in(state.streams[stream], {from, []})}
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl GenServer
  def handle_info({:webtransport, session, {:stream, stream, :bidi, data}}, %{session: session} = state) do
    case Map.fetch(state.streams, stream) do
      {:ok, {from, chunks}} -> {:noreply, put_in(state.streams[stream], {from, [chunks, data]})}
      :error -> {:noreply, state}
    end
  end

  def handle_info({:webtransport, session, {:stream_fin, stream, :bidi, data}}, %{session: session} = state) do
    case Map.pop(state.streams, stream) do
      {{from, chunks}, streams} ->
        GenServer.reply(from, {:ok, IO.iodata_to_binary([chunks, data])})
        {:noreply, %{state | streams: streams}}

      {nil, _streams} ->
        {:noreply, state}
    end
  end

  def handle_info({:webtransport, session, {:stream_closed, stream, reason}}, %{session: session} = state) do
    case Map.pop(state.streams, stream) do
      {{from, _chunks}, streams} ->
        GenServer.reply(from, {:error, {:stream_closed, reason}})
        {:noreply, %{state | streams: streams}}

      {nil, _streams} ->
        {:noreply, state}
    end
  end

  # An idle session closes; the requests in flight fail and the next request connects again.
  def handle_info({:webtransport, session, :closed}, %{session: session} = state) do
    Enum.each(state.streams, fn {_stream, {from, _chunks}} -> GenServer.reply(from, {:error, :session_closed}) end)
    {:noreply, %{state | session: nil, streams: %{}}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  defp charlist_or_nil(nil), do: nil
  defp charlist_or_nil(path), do: String.to_charlist(path)
end
