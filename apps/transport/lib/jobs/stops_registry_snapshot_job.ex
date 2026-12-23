defmodule Transport.Jobs.StopsRegistrySnapshotJob do
  @moduledoc """
  Job in charge of building a snapshot of the stops registry.
  """
  # Only unfinished jobs count: with completed ones in a 1-day window, the daily cron insert skipped runs.
  use Oban.Worker, unique: [period: :infinity, states: :incomplete], tags: ["registry"], max_attempts: 3
  import Transport.S3.AggregatesUploader

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with_tmp_file(fn file ->
      :ok = Transport.Registry.Engine.execute(file)

      upload_aggregate!(
        file,
        "stops_registry_#{timestamp()}.csv",
        "stops_registry_latest.csv"
      )
    end)
  end
end
