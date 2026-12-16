defmodule Hidama do
  @moduledoc """
  Elixir entry point for the hidama native Ecto adapter.

  The adapter talks the store's native HTTP/3 (QUIC) RPC and maps Ecto's query AST
  (from/where/join/select — already relational) onto the store's relational algebra. No SQL,
  no PostgreSQL/CockroachDB wire. Skeleton for M-D.
  """

  @doc "Library version."
  def version, do: "0.0.0-dev"
end
