defmodule HidamaStub.MixProject do
  use Mix.Project

  # A test double of the hidama server: see HidamaStub's moduledoc.
  def project do
    [
      app: :hidama_stub,
      version: "0.0.0-dev",
      elixir: "~> 1.18",
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :public_key, :ssl]]

  defp deps do
    [
      {:hidama, path: "../driver"},
      {:webtransport, "~> 0.5.14"},
      # The stub's storage engine (Apache-2.0); a NIF built from source with cmake.
      {:rocksdb, "== 3.2.1"}
    ]
  end
end
