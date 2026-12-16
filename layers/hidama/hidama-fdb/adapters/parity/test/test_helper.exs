# Runs Ecto's integration suites against one adapter, chosen by PARITY_ADAPTER (hidama or postgres),
# the way ecto_sql's integration_test/pg/test_helper.exs runs them for Ecto.Adapters.Postgres.
Logger.configure(level: :info)

adapter_name = System.get_env("PARITY_ADAPTER", "hidama")

adapter =
  case adapter_name do
    "postgres" -> Ecto.Adapters.Postgres
    "hidama" -> Hidama.EctoAdapter
  end

Application.put_env(:ecto, :primary_key_type, :id)
# The stub has no SQL sandbox: tests share one store and restore it one at a time.
Application.put_env(:ecto, :async_integration_tests, adapter_name == "postgres")
Application.put_env(:ecto_sql, :lock_for_update, "FOR UPDATE")

ecto = Mix.Project.deps_paths()[:ecto]
ecto_sql = Mix.Project.deps_paths()[:ecto_sql]
Code.require_file("#{ecto_sql}/integration_test/support/repo.exs")

repository_config =
  case adapter_name do
    "postgres" ->
      url = "ecto://" <> System.get_env("PG_URL", "postgres:postgres@127.0.0.1") <> "/ecto_test"
      Application.put_env(:hidama_parity, :postgres_url, url)
      # As ecto_sql's pg helper: intervals decode to Duration.
      Postgrex.Types.define(Postgrex.EctoTypes, [], interval_decode_type: Duration)
      [url: url, pool: Ecto.Adapters.SQL.Sandbox, log: false, types: Postgrex.EctoTypes]

    "hidama" ->
      # A fresh store each run: the stub persists its RocksDB data directory across restarts.
      data_directory = Path.join(System.tmp_dir!(), "hidama_parity_#{System.unique_integer([:positive])}")
      File.rm_rf!(data_directory)
      System.at_exit(fn _status -> File.rm_rf(data_directory) end)
      {:ok, stub} = HidamaStub.start(data_directory: data_directory)
      Application.put_env(:hidama_parity, :stub, stub)
      [port: stub.port, cacertfile: stub.cacertfile, space: 1, log: false]
  end

Application.put_env(:ecto_sql, Ecto.Integration.TestRepo, repository_config)
Application.put_env(:ecto_sql, Ecto.Integration.PoolRepo, Keyword.drop(repository_config, [:pool, :types]) ++ [pool_size: 5, max_restarts: 20, max_seconds: 10])

Application.put_env(
  :ecto_sql,
  Ecto.Integration.AdvisoryLockPoolRepo,
  Keyword.drop(repository_config, [:pool, :types]) ++
    [pool_size: 5, migration_source: "advisory_lock_schema_migrations", migration_lock: :pg_advisory_lock]
)

defmodule Ecto.Integration.TestRepo do
  use Ecto.Integration.Repo, otp_app: :ecto_sql, adapter: adapter

  def create_prefix(prefix), do: "create schema #{prefix}"
  def drop_prefix(prefix), do: "drop schema #{prefix}"
  def uuid, do: Ecto.UUID
end

defmodule Ecto.Integration.PoolRepo do
  use Ecto.Integration.Repo, otp_app: :ecto_sql, adapter: adapter
end

defmodule Ecto.Integration.AdvisoryLockPoolRepo do
  use Ecto.Integration.Repo, otp_app: :ecto_sql, adapter: adapter
end

Code.require_file("#{ecto}/integration_test/support/schemas.exs")
Code.require_file("#{ecto_sql}/integration_test/support/migration.exs")

defmodule Ecto.Integration.Case do
  use ExUnit.CaseTemplate

  setup do
    case Application.fetch_env(:hidama_parity, :stub) do
      {:ok, stub} -> :ok = HidamaStub.Store.restore(stub.store)
      :error -> :ok = Ecto.Adapters.SQL.Sandbox.checkout(Ecto.Integration.TestRepo)
    end
  end
end

alias Ecto.Integration.{TestRepo, PoolRepo, AdvisoryLockPoolRepo}

case adapter_name do
  "postgres" ->
    {:ok, _} = Ecto.Adapters.Postgres.ensure_all_started(TestRepo.config(), :temporary)
    _ = Ecto.Adapters.Postgres.storage_down(TestRepo.config())
    :ok = Ecto.Adapters.Postgres.storage_up(TestRepo.config())

  "hidama" ->
    :ok
end

{:ok, _pid} = TestRepo.start_link()
{:ok, _pid} = PoolRepo.start_link()
{:ok, _pid} = AdvisoryLockPoolRepo.start_link()

# ecto_sql's own exclusions for a current PostgreSQL; the same for both adapters, so both runs
# have the same tests.
ExUnit.configure(
  exclude: [:selected_as_with_having, :selected_as_with_order_by_expression, :without_conflict_target],
  formatters: [ExUnit.CLIFormatter, HidamaParity.Formatter],
  timeout: 20_000,
  # Tests share the stub's one store, so they run one at a time; PostgreSQL has the SQL sandbox.
  max_cases:
    case adapter_name do
      "hidama" -> 1
      "postgres" -> System.schedulers_online() * 2
    end
)

# The integration migration needs the adapter's DDL (Ecto.Adapter.Migration). Without it every test
# still runs, and fails, so the denominator stays the same.
case function_exported?(adapter, :execute_ddl, 3) do
  true -> :ok = Ecto.Migrator.up(TestRepo, 0, Ecto.Integration.Migration, log: false)
  false -> :ok
end

case adapter_name do
  "postgres" -> Ecto.Adapters.SQL.Sandbox.mode(TestRepo, :manual)
  "hidama" -> :ok = HidamaStub.Store.checkpoint(Application.fetch_env!(:hidama_parity, :stub).store)
end

Process.flag(:trap_exit, true)
ExUnit.start()
