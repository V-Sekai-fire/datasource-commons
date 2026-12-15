defmodule HidamaStub.Certificate do
  @moduledoc "A throwaway CA and a `localhost` server certificate for the stub. TEST DOUBLE ONLY."

  def write(directory) do
    data =
      :public_key.pkix_test_data(%{
        server_chain: %{
          root: [key: {:namedCurve, :secp256r1}],
          peer: [key: {:namedCurve, :secp256r1}, extensions: [subject_alternative_name("localhost")]]
        },
        client_chain: %{root: [key: {:namedCurve, :secp256r1}], peer: [key: {:namedCurve, :secp256r1}]}
      })

    server = Map.fetch!(data, :server_config)
    {key_type, key_der} = Keyword.fetch!(server, :key)
    files = %{
      certfile: Path.join(directory, "server.pem"),
      keyfile: Path.join(directory, "server-key.pem"),
      cacertfile: Path.join(directory, "ca.pem")
    }

    with :ok <- File.mkdir_p(directory),
         :ok <- File.write(files.certfile, pem(:Certificate, [Keyword.fetch!(server, :cert)])),
         :ok <- File.write(files.keyfile, :public_key.pem_encode([{key_type, key_der, :not_encrypted}])),
         :ok <- File.write(files.cacertfile, pem(:Certificate, Keyword.fetch!(server, :cacerts))) do
      {:ok, files}
    end
  end

  defp pem(type, ders), do: :public_key.pem_encode(Enum.map(ders, &{type, &1, :not_encrypted}))

  defp subject_alternative_name(host),
    do: {:Extension, {2, 5, 29, 17}, false, [{:dNSName, String.to_charlist(host)}]}
end
