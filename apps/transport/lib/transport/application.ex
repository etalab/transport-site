defmodule Transport.Application do
  require Logger

  @moduledoc """
  See https://hexdocs.pm/elixir/Application.html
  for more information on OTP Applications
  """

  use Application
  use Task
  import Cachex.Spec
  alias Transport.{CachedFiles, DatasetIndex, ImportDataWorker, SearchCommunes}
  alias TransportWeb.Endpoint

  @cache_name :transport
  # for DRY external reference
  def cache_name, do: @cache_name

  def start(_type, _args) do
    if worker_enabled?() or webserver_enabled?() do
      Logger.info("Booting in #{boot_mode_label()} mode...")
    end

    warm_up_polars_lazy_engine()

    children =
      [
        DB.Repo,
        {Cachex, name: @cache_name},
        TransportWeb.Endpoint,
        ImportDataWorker,
        CachedFiles,
        SearchCommunes,
        DatasetIndex,
        {Phoenix.PubSub, [name: TransportWeb.PubSub, adapter: Phoenix.PubSub.PG2]},
        TransportWeb.Presence,
        # Oban is "always started", but muted via `config/runtime.exs` for cases like
        # tests, IEx usage, front-end only mode etc.
        {Oban, Application.fetch_env!(:transport, Oban)},
        Transport.PhoenixDashboardTelemetry,
        Transport.Vault,
        {Finch, name: Unlock.Finch},
        Supervisor.child_spec(
          {Cachex,
           name: Unlock.Cachex,
           expiration: expiration(default: :timer.seconds(Unlock.Shared.default_cache_expiration_seconds()))},
          id: :unlock_cachex
        ),
        Unlock.BatchMetrics,
        Unlock.DynamicIRVESupervisor
      ]
      |> add_quantum_scheduler()
      |> add_if(fn -> run_explore_vehicle_positions_poller?() end, Transport.ExploreVehiclePositionsPoller)
      |> add_if(fn -> preemptive_caching?() end, Transport.PreemptiveHomeStatsCache)
      |> add_if(fn -> preemptive_caching?() end, Transport.PreemptiveAPICache)
      |> add_if(fn -> preemptive_caching?() end, Transport.PreemptiveStatsCache)
      |> add_if(fn -> enforce_ttl?() end, Unlock.EnforceTTL)
      ## manually add a children supervisor that is not scheduled
      |> Kernel.++([{Task.Supervisor, name: ImportTaskSupervisor}])

    :ok = Transport.Jobs.ObanLogger.setup()

    :ok = Transport.Telemetry.setup()
    :ok = Transport.AppSignal.EctoTelemetry.setup()

    LoggerBackends.add(Sentry.LoggerBackend)

    opts = [strategy: :one_for_one, name: Transport.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Polars lazily builds a global async runtime on the first lazy query; if that fails (e.g. no file descriptor
  # left under traffic), it stays poisoned until restart. Build it before serving, and fail the boot otherwise.
  @doc false
  def warm_up_polars_lazy_engine do
    Explorer.DataFrame.new([a: [1]], lazy: true) |> Explorer.DataFrame.collect()
  end

  defp boot_mode_label do
    cond do
      worker_only?() -> "worker-only"
      webserver_only?() -> "webserver-only"
      dual_mode?() -> "worker+webserver"
    end
  end

  def webserver_enabled?, do: Application.fetch_env!(:transport, :webserver)
  def worker_enabled?, do: Application.fetch_env!(:transport, :worker)
  def worker_only?, do: worker_enabled?() && !webserver_enabled?()
  def webserver_only?, do: webserver_enabled?() && !worker_enabled?()
  def dual_mode?, do: worker_enabled?() && webserver_enabled?()

  def run_explore_vehicle_positions_poller?,
    do: webserver_enabled?() && Application.fetch_env!(:transport, :explore_vehicle_positions_poller_enabled)

  def preemptive_caching?,
    do: webserver_enabled?() && Application.fetch_env!(:transport, :app_env) in [:production, :staging]

  defp add_if(children, condition, child) do
    if condition.() do
      children ++ [child]
    else
      children
    end
  end

  defp add_quantum_scheduler(children) do
    if Application.fetch_env!(:transport, :quantum_scheduler_enabled) do
      [Transport.QuantumScheduler | children]
    else
      children
    end
  end

  defp enforce_ttl?, do: Application.fetch_env!(:transport, :unlock_enforce_ttl)

  def config_change(changed, _new, removed) do
    Endpoint.config_change(changed, removed)
    :ok
  end
end
