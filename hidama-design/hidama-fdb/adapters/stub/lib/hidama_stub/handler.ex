defmodule HidamaStub.Handler do
  @moduledoc """
  The `webtransport_handler` of the stub: one bidirectional stream per request, the request frame
  buffered until FIN, then the response frames and FIN. TEST DOUBLE ONLY.
  """

  alias Hidama.Wire
  alias HidamaStub.Requests

  def select_protocol(offered, _options) do
    case Enum.member?(offered, Wire.subprotocol()) do
      true -> {:ok, Wire.subprotocol()}
      false -> {:reject, 400}
    end
  end

  def init(_session, _request, options), do: {:ok, %{store: Map.fetch!(options, :store), buffers: %{}}}

  def handle_stream(stream, :bidi, data, state),
    do: {:ok, %{state | buffers: Map.update(state.buffers, stream, data, &(&1 <> data))}}

  def handle_stream(_stream, :uni, _data, state), do: {:ok, state}

  def handle_stream_fin(stream, :bidi, data, state) do
    {buffered, buffers} = Map.pop(state.buffers, stream, <<>>)
    {:ok, %{state | buffers: buffers}, [{:send, stream, respond(state.store, buffered <> data), :fin}]}
  end

  def handle_stream_fin(_stream, :uni, _data, state), do: {:ok, state}

  def handle_datagram(_data, state), do: {:ok, state}

  def handle_stream_closed(stream, _reason, state), do: {:ok, %{state | buffers: Map.delete(state.buffers, stream)}}

  def terminate(_reason, _state), do: :ok

  # A request is exactly one frame; anything else is malformed.
  defp respond(store, bytes) do
    responses =
      case Wire.split_frames(bytes) do
        {:ok, [payload], <<>>} -> Requests.answer(store, payload)
        _malformed -> [Wire.error("malformed")]
      end

    IO.iodata_to_binary(Enum.map(responses, &Wire.frame/1))
  end
end
