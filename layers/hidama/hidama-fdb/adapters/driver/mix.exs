defmodule Hidama.MixProject do
  use Mix.Project

  # Consumed in dev as a GitHub dependency:
  #   {:hidama, github: "V-Sekai-fire/hidama-netphysd", sparse: "hidama-fdb/adapters/driver"}
  # Hex.pm publishing is deferred to GA.
  def project do
    [
      app: :hidama,
      version: "0.0.0-dev",
      elixir: "~> 1.18",
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :public_key, :ssl]]

  defp deps do
    [
      {:ecto, "~> 3.12"},
      # Ecto.Adapter.Migration and its DDL structs.
      {:ecto_sql, "~> 3.12"},
      # Pure-Erlang WebTransport over HTTP/3 (Apache-2.0); it brings the pure-Erlang quic.
      {:webtransport, "~> 0.5.14"}
    ]
  end
end
