defmodule HidamaStub do
  @moduledoc """
  A stub hidama server. **TEST DOUBLE ONLY**: it is not the hidama server, and its RocksDB store is
  not the real store, which is FoundationDB. It exists so that `Hidama.EctoAdapter` can be built and
  measured before the server's API runs on FoundationDB.

  It speaks the logic API over HTTP/3, version 1 (`docs/design/ecto-wire-v1.md`) exactly, over the
  same pure-Erlang `webtransport` stack the adapter uses, and evaluates goals with a small microKanren
  (`HidamaStub.Kanren`) over tuple-encoded rows (`HidamaStub.Store`). The golden vectors in
  `domain/spec/corpus/wire-v1.txt` test it.
  """

  @doc """
  Starts a store on `:data_directory` and an HTTP/3 listener on `:port` (0 picks one). Answers the
  port, the store, the listener name and the CA certificate file a client verifies the server with.
  """
  def start(options \\ []) do
    name = Keyword.get(options, :name, :"hidama_stub_#{System.unique_integer([:positive])}")
    scratch = Path.join(System.tmp_dir!(), Atom.to_string(name))
    data_directory = Keyword.get(options, :data_directory, Path.join(scratch, "data"))
    {:ok, certificate_files} = HidamaStub.Certificate.write(Path.join(scratch, "tls"))
    {:ok, store} = HidamaStub.Store.start_link(name: Module.concat(name, Store), directory: data_directory)

    listener_options = %{
      transport: :h3,
      port: Keyword.get(options, :port, 0),
      certfile: String.to_charlist(certificate_files.certfile),
      keyfile: String.to_charlist(certificate_files.keyfile),
      handler: HidamaStub.Handler,
      handler_opts: %{store: store}
    }

    with {:ok, _listener} <- :webtransport.start_listener(name, listener_options),
         {:ok, {_address, port}} <- :webtransport.listener_sockname(name) do
      {:ok, %{name: name, port: port, store: store, cacertfile: certificate_files.cacertfile}}
    end
  end

  def stop(%{name: name, store: store}) do
    :ok = :webtransport.stop_listener(name)

    case Process.alive?(store) do
      true -> GenServer.stop(store)
      false -> :ok
    end
  end
end
