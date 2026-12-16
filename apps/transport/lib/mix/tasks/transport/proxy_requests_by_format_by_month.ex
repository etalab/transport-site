defmodule Mix.Tasks.Transport.ProxyRequestsByFormatByMonth do
  @moduledoc """
  Requests served by the proxy (proxy.transport.data.gouv.fr), by format and month, exported as CSV.

  `external` counts requests from reusers, `internal` counts requests from the proxy to producers.

  A feed gets the format of the catalogue resource pointing to it, otherwise the format implied
  by its proxy config type (`unlock_config_fetcher`, the local copy in dev), otherwise `inconnu`
  (feed removed from both since).

  ## Usage

      mix Transport.ProxyRequestsByFormatByMonth [--output FILE]
  """

  use Mix.Task
  require Logger
  import Ecto.Query

  @external "proxy:request:external"
  @internal "proxy:request:internal"
  @unknown "inconnu"

  @doc false
  def run(args) do
    # TODO: adapt or make configurable - quick hack to connect to pg prod read-only
    # Repo only and read-only session: safe to run against the production database
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = DB.Repo.start_link(pool_size: 1, parameters: [default_transaction_read_only: "on"])

    {opts, _, _} = OptionParser.parse(args, switches: [output: :string])

    rows = rows()

    csv =
      [{"format", "year_month", "external", "internal"} | rows]
      |> Enum.map_join("", fn row -> (row |> Tuple.to_list() |> Enum.join(",")) <> "\n" end)

    case opts[:output] do
      nil ->
        IO.write(csv)

      path ->
        File.write!(path, csv)
        Logger.info("Wrote #{length(rows)} rows to #{path}")
    end
  end

  def rows do
    formats = Map.merge(config_formats(), catalogue_formats())

    from(m in DB.Metrics,
      where: m.event in [@external, @internal],
      group_by: [fragment("identifier"), fragment("year_month"), m.event],
      select: {
        # aggregate feeds use `proxy:identifier:sub_identifier` targets
        fragment("split_part(?, ':', 2) as identifier", m.target),
        fragment("to_char(?, 'YYYY-MM') as year_month", m.period),
        m.event,
        sum(m.count)
      }
    )
    |> DB.Repo.all()
    |> Enum.group_by(
      fn {identifier, year_month, _event, _count} -> {Map.get(formats, identifier, @unknown), year_month} end,
      fn {_identifier, _year_month, event, count} -> {event, count} end
    )
    |> Enum.map(fn {{format, year_month}, counts} ->
      {format, year_month, sum_for(counts, @external), sum_for(counts, @internal)}
    end)
    |> Enum.sort()
  end

  defp sum_for(counts, event), do: for({^event, count} <- counts, reduce: 0, do: (acc -> acc + count))

  # Resource URLs may carry a suffix (`/gbfs.json`, `?format=csv`) or be wrapped (urldefense).
  defp catalogue_formats do
    from(r in DB.Resource,
      where: like(r.url, "%proxy.transport.data.gouv.fr/resource/%"),
      select: {r.url, r.format}
    )
    |> DB.Repo.all()
    |> Enum.group_by(
      fn {url, _format} ->
        Regex.run(~r{proxy\.transport\.data\.gouv\.fr/resource/([A-Za-z0-9-]+)}, url) |> List.last()
      end,
      fn {_url, format} -> format end
    )
    |> Map.new(fn {identifier, formats} -> {identifier, formats |> Enum.uniq() |> Enum.sort() |> Enum.join(" / ")} end)
  end

  defp config_formats do
    Application.fetch_env!(:transport, :unlock_config_fetcher).fetch_config!()
    |> Enum.flat_map(fn {identifier, item} ->
      case config_format(item) do
        nil -> []
        format -> [{identifier, format}]
      end
    end)
    |> Map.new()
  end

  defp config_format(%Unlock.Config.Item.GBFS{}), do: "gbfs"
  defp config_format(%Unlock.Config.Item.Generic.HTTP{subtype: "gtfs-rt"}), do: "gtfs-rt"
  defp config_format(%Unlock.Config.Item.S3{path: path}), do: path |> Path.extname() |> String.trim_leading(".")
  defp config_format(%Unlock.Config.Item.DynamicIRVEAggregate{}), do: "csv"
  defp config_format(_generic_http), do: nil
end
