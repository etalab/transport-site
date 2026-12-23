defmodule Transport.Test.Transport.Jobs.DailyCronJobsUniquenessTest do
  use ExUnit.Case, async: true

  setup do
    Ecto.Adapters.SQL.Sandbox.checkout(DB.Repo)
  end

  @workers [
    Transport.Jobs.CleanOnDemandValidationJob,
    Transport.Jobs.IRVEConsolidationJob,
    Transport.Jobs.StopsRegistrySnapshotJob
  ]

  Enum.each(@workers, fn worker ->
    test "#{inspect(worker)}: a completed run doesn't block the next one" do
      %{} |> unquote(worker).new() |> Oban.insert!() |> set_state(state: "completed", completed_at: DateTime.utc_now())

      assert %Oban.Job{conflict?: false} = %{} |> unquote(worker).new() |> Oban.insert!()
    end

    test "#{inspect(worker)}: an executing run blocks the next one" do
      %Oban.Job{id: id} =
        %{}
        |> unquote(worker).new()
        |> Oban.insert!()
        |> set_state(state: "executing", attempted_at: DateTime.utc_now())

      assert %Oban.Job{conflict?: true, id: ^id} = %{} |> unquote(worker).new() |> Oban.insert!()
    end
  end)

  defp set_state(job, changes), do: job |> Ecto.Changeset.change(changes) |> DB.Repo.update!()
end
