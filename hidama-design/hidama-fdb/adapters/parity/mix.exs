defmodule HidamaParity.MixProject do
  use Mix.Project

  # Ecto's own integration suites, pinned, run against Hidama.EctoAdapter (with the stub server) and
  # against PostgreSQL. ratchet.txt records the outcome of every test for both.
  def project do
    [
      app: :hidama_parity,
      version: "0.0.0-dev",
      elixir: "~> 1.18",
      elixirc_paths: ["lib"],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :public_key, :ssl]]

  defp deps do
    [
      {:ecto, "== 3.15.0"},
      {:ecto_sql, "== 3.15.0"},
      {:postgrex, "~> 0.20"},
      {:jason, "~> 1.4"},
      {:hidama, path: "../driver", override: true},
      {:hidama_stub, path: "../stub"}
    ]
  end
end
