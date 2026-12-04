# mix run --no-start scripts/irve/station-consistency.exs [source]
#
# Station-level consistency of the IRVE static consolidation, see
# https://github.com/transportdatagouvfr/consolidation-irve-data-quality/issues/13.
# Our deduplication works on PDC (`id_pdc_itinerance`), so a station (`id_station_itinerance`) of the published file can
# get its PDC from several files ("mixed" stations), each with its own station attributes. Prints:
# 1. mixed stations in the published file, how they happen, and the station attributes in conflict;
# 2. what keeping a single file per station id would cost under three choice rules: PDC lost, whether they look stale
#    (older `date_maj` than the kept file, no recent status in the dynamic consolidation);
# 3. station ids that differ between files for the same PDC or the same place;
# 4. station id misuses: ids shaped like PDC ids, several ids at the same place in one file (and whether they look like
#    a single station split up), one id over places more than 1 km apart.
#
# source: transport-avec-doublons (default) or a local copy of it, see support/sources.exs. The published file is its
# rows with a kept `deduplication_status`; soft-deleted files and `Non concerné` PDC are left out everywhere.
# Coordinates are the corrected ones (`consolidated_longitude`, `consolidated_latitude`); [0, 0] counts as missing.

Code.require_file("support/sources.exs", __DIR__)

defmodule StationConsistency do
  require Explorer.DataFrame, as: DF
  alias Explorer.Series
  alias IRVEScripts.Sources

  @dynamic_source "https://proxy.transport.data.gouv.fr/resource/consolidation-nationale-irve-dynamique"
  @dynamic_days 30
  @published_statuses ~w(unique kept_because_in_prioritary_dataset kept_because_date_maj_more_recent
    kept_because_resource_more_recent kept_because_exact_duplicate_in_same_file)
  @station_attributes ~w(contact_operateur nom_enseigne nom_station implantation_station adresse_station coordonneesXY
    nbre_pdc condition_acces horaires station_deux_roues)
  @columns ~w(id_pdc_itinerance id_station_itinerance date_maj consolidated_longitude consolidated_latitude
    datagouv_dataset_id datagouv_resource_id datagouv_organization_or_owner datagouv_last_modified
    deduplication_status nom_operateur) ++ @station_attributes

  def run(argv) do
    {[], args} = OptionParser.parse!(argv, strict: [])
    live = (List.first(args) || "transport-avec-doublons") |> Sources.resolve() |> load_live_rows()
    published = DF.filter(live, published)
    IO.puts("Live rows: #{DF.n_rows(live)}, published PDC: #{DF.n_rows(published)}")

    with_station = DF.filter(live, id_station_itinerance != "Non concerné")

    mixed_stations(DF.filter(with_station, published))
    one_file_per_station(with_station, published)
    station_ids_across_files(with_station)
    station_id_misuses(with_station)
  end

  defp load_live_rows(path) do
    published_statuses = @published_statuses

    path
    |> DF.from_csv!(columns: @columns, infer_schema_length: 0)
    |> DF.filter(deduplication_status not in ["removed_because_soft_deleted", "removed_because_non_concerne"])
    |> DF.mutate(
      published: deduplication_status in ^published_statuses,
      org: strip(datagouv_organization_or_owner),
      lon: cast(consolidated_longitude, {:f, 64}),
      lat: cast(consolidated_latitude, {:f, 64})
    )
  end

  defp mixed_stations(published) do
    section("1. Mixed stations in the published file")

    per_file =
      published
      |> DF.group_by(~w(id_station_itinerance datagouv_resource_id org))
      |> DF.summarise(pdc: size(id_pdc_itinerance), contested: sum(cast(deduplication_status != "unique", :integer)))

    stations =
      per_file
      |> DF.group_by("id_station_itinerance")
      |> DF.summarise(
        files: size(pdc),
        orgs: n_distinct(org),
        pdc: sum(pdc),
        contested_winners: sum(cast(contested > 0, :integer))
      )

    mixed = DF.filter(stations, files > 1)

    IO.puts("""
    Station ids: #{DF.n_rows(stations)}
    With PDC from 2+ files: #{DF.n_rows(mixed)} stations, #{sum(mixed, "pdc")} PDC \
    (from 2+ organisations: #{mixed |> DF.filter(orgs > 1) |> DF.n_rows()} stations)

    How (a PDC is contested when several files list it):
    """)

    mixed
    |> DF.mutate(
      mechanism:
        cond do
          contested_winners >= 2 -> "split: contested PDC won by different files"
          contested_winners == 1 -> "complement: one file won the contested PDC, others add PDC only they list"
          true -> "disjoint: each file lists PDC no other file has"
        end
    )
    |> DF.group_by("mechanism")
    |> DF.summarise(stations: size(pdc), pdc: sum(pdc))
    |> DF.sort_by(desc: stations)
    |> DF.print(limit: :infinity)

    per_file
    |> DF.join(DF.select(mixed, ["id_station_itinerance"]), on: "id_station_itinerance")
    |> org_combinations("id_station_itinerance")
    |> print_top("Organisations of mixed stations:")

    attribute_conflicts(published, stations)
  end

  defp attribute_conflicts(published, stations) do
    files_by_station = DF.select(stations, ~w(id_station_itinerance files))

    @station_attributes
    |> Enum.map(fn attribute ->
      conflicts =
        published
        |> DF.group_by("id_station_itinerance")
        |> DF.summarise(values: n_distinct(col(^attribute)), pdc: size(id_pdc_itinerance))
        |> DF.filter(values > 1)
        |> DF.join(files_by_station, on: "id_station_itinerance")

      %{
        "attribute" => attribute,
        "pdc_in_conflict" => sum(conflicts, "pdc"),
        "in_mixed_stations" => conflicts |> DF.filter(files > 1) |> sum("pdc"),
        "in_single_file_stations" => conflicts |> DF.filter(files == 1) |> sum("pdc")
      }
    end)
    |> DF.new()
    |> DF.select(~w(attribute pdc_in_conflict in_mixed_stations in_single_file_stations))
    |> tap(fn _ -> IO.puts("\nPDC of stations with 2+ values for an attribute:") end)
    |> DF.print(limit: :infinity)
  end

  defp one_file_per_station(with_station, published) do
    section("2. Keeping a single file per station id")

    instances = station_instances(with_station)
    published_ids = id_set(published)
    non_concerne_ids = published |> DF.filter(id_station_itinerance == "Non concerné") |> id_set()
    published_rows = published |> DF.filter(id_station_itinerance != "Non concerné") |> DF.to_rows()
    live_ids = recently_live_ids()
    live_share = live_share_by_org(published_rows, live_ids)

    IO.puts("""
    Station ids listed by 2+ files (all live rows): #{Enum.count(instances, fn {_, files} -> length(files) > 1 end)} \
    of #{map_size(instances)}
    Published PDC with a dynamic status in the last #{@dynamic_days} days: \
    #{Float.round(MapSet.size(MapSet.intersection(published_ids, live_ids)) / MapSet.size(published_ids) * 100, 1)} %
    """)

    for {label, preference} <- choice_rules() do
      chosen = Map.new(instances, fn {station, files} -> {station, Enum.max_by(files, preference)} end)
      kept = DF.join(with_station, chosen_files(chosen), on: ~w(id_station_itinerance datagouv_resource_id))
      kept_ids = kept |> id_set() |> MapSet.union(non_concerne_ids)
      lost = MapSet.difference(published_ids, kept_ids)
      lost_rows = Enum.filter(published_rows, &MapSet.member?(lost, &1["id_pdc_itinerance"]))
      expected_live = lost_rows |> Enum.map(&live_share[&1["org"]]) |> Enum.sum() |> round()

      IO.puts("""
      == #{label}
      PDC kept: #{MapSet.size(kept_ids)} (lost #{MapSet.size(lost)}, gained #{MapSet.size(MapSet.difference(kept_ids, published_ids))})
      PDC left in 2+ kept stations (a PDC pass is still needed): #{kept |> DF.distinct(~w(id_pdc_itinerance id_station_itinerance)) |> DF.group_by("id_pdc_itinerance") |> DF.summarise(n: size(id_station_itinerance)) |> DF.filter(n > 1) |> DF.n_rows()}
      Lost PDC with a recent dynamic status: #{Enum.count(lost, &MapSet.member?(live_ids, &1))} \
      (#{expected_live} if they were as live as the other published PDC of their organisation)
      """)

      lost_rows
      |> Enum.frequencies_by(&freshness(&1, chosen))
      |> print_top("Lost PDC, date_maj compared to the kept file:")

      lost_rows
      |> Enum.frequencies_by(&"#{&1["org"]} → station kept from #{chosen[&1["id_station_itinerance"]]["org"]}")
      |> print_top("Lost PDC by organisation:")

      IO.puts("")
    end
  end

  defp station_instances(with_station) do
    priorities =
      "apps/transport/priv/irve_prioritary_datasets.yml"
      |> YamlElixir.read_from_file!()
      |> Map.new(&{&1["datagouv_dataset_id"], &1["priority"]})

    with_station
    |> DF.group_by(~w(id_station_itinerance datagouv_resource_id datagouv_dataset_id org datagouv_last_modified))
    |> DF.summarise(pdc: size(id_pdc_itinerance), date_maj: max(date_maj |> strptime("%Y-%m-%d") |> cast(:date)))
    |> DF.mutate(date_maj: cast(date_maj, :string))
    |> DF.to_rows()
    |> Enum.map(&Map.put(&1, "priority", Map.get(priorities, &1["datagouv_dataset_id"], 99)))
    |> Enum.group_by(& &1["id_station_itinerance"])
  end

  # Higher is better; ISO dates and timestamps (all in +0000) compare as strings.
  defp choice_rules do
    [
      {"priority dataset, then date_maj, then last_modified (today's PDC rules, applied to stations)",
       &{-&1["priority"], &1["date_maj"], &1["datagouv_last_modified"], &1["pdc"]}},
      {"date_maj, then last_modified, then priority dataset (freshness first)",
       &{&1["date_maj"], &1["datagouv_last_modified"], -&1["priority"], &1["pdc"]}},
      {"most PDC, then priority dataset, then date_maj",
       &{&1["pdc"], -&1["priority"], &1["date_maj"], &1["datagouv_last_modified"]}}
    ]
  end

  defp chosen_files(chosen) do
    chosen
    |> Map.values()
    |> Enum.map(&Map.take(&1, ~w(id_station_itinerance datagouv_resource_id)))
    |> DF.new()
  end

  defp freshness(row, chosen) do
    kept_date_maj = chosen[row["id_station_itinerance"]]["date_maj"]

    cond do
      row["date_maj"] < kept_date_maj -> "older"
      row["date_maj"] == kept_date_maj -> "same"
      true -> "more recent"
    end
  end

  defp recently_live_ids do
    since = Date.utc_today() |> Date.add(-@dynamic_days) |> Date.to_iso8601()
    dynamic = @dynamic_source |> Sources.resolve() |> DF.from_csv!(infer_schema_length: 0)

    Enum.zip(Series.to_list(dynamic["id_pdc_itinerance"]), Series.to_list(dynamic["horodatage"]))
    |> Enum.filter(fn {_, timestamp} -> timestamp && timestamp >= since end)
    |> MapSet.new(fn {id, _} -> id end)
  end

  defp live_share_by_org(published_rows, live_ids) do
    published_rows
    |> Enum.group_by(& &1["org"], &MapSet.member?(live_ids, &1["id_pdc_itinerance"]))
    |> Map.new(fn {org, live?} -> {org, Enum.count(live?, & &1) / length(live?)} end)
  end

  defp station_ids_across_files(with_station) do
    section("3. Station ids that differ between files")

    conflicts =
      with_station
      |> DF.group_by("id_pdc_itinerance")
      |> DF.summarise(stations: n_distinct(id_station_itinerance), files: n_distinct(datagouv_resource_id))

    rows =
      with_station
      |> DF.join(conflicts |> DF.filter(stations > 1) |> DF.select(["id_pdc_itinerance"]), on: "id_pdc_itinerance")

    IO.puts("""
    PDC listed by 2+ files: #{conflicts |> DF.filter(files > 1) |> DF.n_rows()}, \
    under 2+ station ids: #{conflicts |> DF.filter(stations > 1) |> DF.n_rows()}
    """)

    rows |> org_combinations("id_pdc_itinerance") |> print_top("Organisations:")

    IO.puts("\nExamples:")

    rows
    |> DF.distinct(~w(id_pdc_itinerance id_station_itinerance org))
    |> DF.to_rows()
    |> Enum.group_by(& &1["id_pdc_itinerance"])
    |> Enum.take(5)
    |> Enum.each(fn {pdc, stations} ->
      IO.puts("  #{pdc}: " <> Enum.map_join(stations, " | ", &"#{&1["id_station_itinerance"]} (#{&1["org"]})"))
    end)

    same_place_in_published_file(with_station)
  end

  defp same_place_in_published_file(with_station) do
    cells =
      with_station
      |> DF.filter(published)
      |> with_coordinates()
      |> DF.group_by("id_station_itinerance")
      |> DF.summarise(
        pdc: size(id_pdc_itinerance),
        file: first(datagouv_resource_id),
        org: first(org),
        cell_lon: first(round(lon, 4)),
        cell_lat: first(round(lat, 4))
      )

    shared =
      cells
      |> DF.group_by(~w(cell_lon cell_lat))
      |> DF.summarise(station_ids: size(pdc), files: n_distinct(file), pdc: sum(pdc))
      |> DF.filter(station_ids > 1 and files > 1)

    IO.puts("""

    Published file, ~10 m cells holding station ids from 2+ files: #{DF.n_rows(shared)} cells, \
    #{sum(shared, "station_ids")} station ids, #{sum(shared, "pdc")} PDC
    """)

    cells
    |> DF.join(DF.select(shared, ~w(cell_lon cell_lat)), on: ~w(cell_lon cell_lat))
    |> DF.mutate(cell: cell_lon * 1_000_000 + cell_lat)
    |> org_combinations("cell")
    |> print_top("Organisations:")
  end

  defp station_id_misuses(with_station) do
    section("4. Station id misuses inside a file")
    pdc_shaped_ids(with_station)
    several_ids_at_one_place(with_station)
    one_id_over_far_apart_places(with_station)
  end

  defp pdc_shaped_ids(with_station) do
    ids =
      with_station
      |> DF.group_by(~w(datagouv_resource_id org id_station_itinerance))
      |> DF.summarise(
        pdc: size(id_pdc_itinerance),
        published: sum(cast(published, :integer)),
        equal_to_a_pdc_id: sum(cast(id_station_itinerance == id_pdc_itinerance, :integer))
      )
      |> DF.filter(substring(id_station_itinerance, 5, 1) != "P" or equal_to_a_pdc_id > 0)
      |> DF.mutate(equal: equal_to_a_pdc_id > 0)

    equal = DF.filter(ids, equal)
    format_only = DF.filter(ids, not equal)

    IO.puts("""
    Station id equal to one of its PDC ids (one station per PDC): #{DF.n_rows(equal)} (file × station id), \
    #{sum(equal, "pdc")} PDC (#{sum(equal, "published")} published)
    Other station ids without the `P` after the operator prefix: #{DF.n_rows(format_only)}, \
    #{sum(format_only, "pdc")} PDC (#{sum(format_only, "published")} published)
    """)

    ids
    |> DF.group_by("org")
    |> DF.summarise(
      equal_to_a_pdc_id: sum(cast(equal, :integer)),
      equal_published: sum(published * cast(equal, :integer)),
      without_p: sum(cast(not equal, :integer)),
      without_p_published: sum(published * cast(not equal, :integer))
    )
    |> DF.mutate(station_ids: equal_to_a_pdc_id + without_p)
    |> DF.sort_by(desc: station_ids)
    |> DF.head(12)
    |> DF.print(limit: :infinity)
  end

  # A place = same file, same operator, same coordinates (5 decimals): splitting stations repeat the station's
  # coordinates on every id, nearby-but-different coordinates add almost nothing.
  defp several_ids_at_one_place(with_station) do
    IO.puts("\nSeveral station ids of one operator at the same place in one file (merging would remove ids − places):")

    for {label, rows} <- [{"published file", DF.filter(with_station, published)}, {"all live files", with_station}] do
      places = places_with_several_ids(rows)
      IO.puts("\n#{label}: #{station_id_count(rows)} station ids (file × station id)")

      places
      |> DF.group_by("verdict")
      |> DF.summarise(places: size(ids), station_ids: sum(ids), removable_ids: sum(ids) - size(ids), pdc: sum(pdc))
      |> DF.sort_by(asc: verdict)
      |> DF.print(limit: :infinity)

      places
      |> DF.filter(contains(verdict, "one station"))
      |> DF.group_by("org")
      |> DF.summarise(places: size(ids), station_ids: sum(ids), removable_ids: sum(ids) - size(ids), pdc: sum(pdc))
      |> DF.sort_by(desc: removable_ids)
      |> DF.head(12)
      |> tap(fn _ -> IO.puts("Organisations, verdicts 1 to 3:") end)
      |> DF.print(limit: :infinity)
    end

    IO.puts("\nnbre_pdc compared to the station's rows in the same file:")

    with_station
    |> DF.group_by(~w(datagouv_resource_id id_station_itinerance))
    |> DF.summarise(
      rows: size(id_pdc_itinerance),
      values: n_distinct(nbre_pdc),
      nbre_pdc: first(cast(nbre_pdc, :integer))
    )
    |> DF.mutate(
      case:
        cond do
          values > 1 -> "nbre_pdc varies inside the station"
          nbre_pdc == rows -> "equal"
          rows == 1 -> "1 row, nbre_pdc > 1"
          nbre_pdc > rows -> "fewer rows than nbre_pdc"
          true -> "more rows than nbre_pdc"
        end
    )
    |> DF.group_by("case")
    |> DF.summarise(stations: size(rows), pdc: sum(rows))
    |> DF.sort_by(desc: stations)
    |> DF.print(limit: :infinity)
  end

  defp places_with_several_ids(rows) do
    place = ~w(datagouv_resource_id org operator place_lon place_lat)

    stations =
      rows
      |> with_coordinates()
      |> DF.mutate(
        place_lon: round(lon, 5),
        place_lat: round(lat, 5),
        operator: nom_operateur |> downcase() |> strip(),
        name: nom_station |> downcase() |> strip(),
        address: adresse_station |> downcase() |> strip()
      )
      |> DF.group_by(place ++ ["id_station_itinerance"])
      |> DF.summarise(
        rows: size(id_pdc_itinerance),
        nbre_pdc: first(cast(nbre_pdc, :integer)),
        name: first(name),
        address: first(address)
      )

    stations
    |> DF.group_by(place)
    |> DF.summarise(ids: size(rows), place_rows: sum(rows))
    |> DF.filter(ids > 1)
    |> then(&DF.join(stations, &1, on: place))
    |> DF.group_by(place)
    |> DF.summarise(
      ids: first(ids),
      pdc: first(place_rows),
      names: n_distinct(name),
      addresses: n_distinct(address),
      nbre_pdc_is_place: sum(cast(nbre_pdc == place_rows, :integer)),
      nbre_pdc_is_own_rows: sum(cast(nbre_pdc == rows, :integer))
    )
    |> DF.mutate(
      verdict:
        cond do
          nbre_pdc_is_place == ids -> "1. one station: every id's nbre_pdc counts the whole place"
          names == 1 and addresses == 1 -> "2. one station: same name and address"
          addresses == 1 and nbre_pdc_is_own_rows < ids -> "3. one station? same address, nbre_pdc not per id"
          addresses == 1 -> "4. unsure: same address, each id's nbre_pdc counts its own PDC"
          true -> "5. probably distinct: addresses differ"
        end
    )
  end

  defp station_id_count(rows), do: rows |> DF.distinct(~w(datagouv_resource_id id_station_itinerance)) |> DF.n_rows()

  defp one_id_over_far_apart_places(with_station) do
    per_file =
      with_station
      |> with_coordinates()
      |> DF.group_by(~w(datagouv_resource_id org id_station_itinerance))
      |> DF.summarise(
        pdc: size(id_pdc_itinerance),
        published: sum(cast(published, :integer)),
        min_lon: min(lon),
        max_lon: max(lon),
        min_lat: min(lat),
        max_lat: max(lat)
      )
      |> with_spread_km()

    IO.puts("\nStation ids over places far apart, in one file (file × station id):")

    for km <- [1, 10, 100] do
      far = DF.filter(per_file, spread_km > ^km)

      IO.puts(
        "  > #{km} km: #{DF.n_rows(far)} station ids, #{sum(far, "pdc")} PDC (#{sum(far, "published")} published), " <>
          "#{far["datagouv_resource_id"] |> Series.n_distinct()} files"
      )
    end

    per_file
    |> DF.filter(spread_km > 1)
    |> DF.group_by("org")
    |> DF.summarise(station_ids: size(pdc), pdc: sum(pdc), published: sum(published), max_km: max(round(spread_km, 0)))
    |> DF.sort_by(desc: station_ids)
    |> DF.head(12)
    |> DF.print(limit: :infinity)

    across =
      per_file
      |> DF.filter(spread_km <= 1)
      |> DF.mutate(lon: (min_lon + max_lon) / 2, lat: (min_lat + max_lat) / 2)
      |> DF.group_by("id_station_itinerance")
      |> DF.summarise(
        files: size(pdc),
        orgs: n_distinct(org),
        min_lon: min(lon),
        max_lon: max(lon),
        min_lat: min(lat),
        max_lat: max(lat)
      )
      |> DF.filter(files > 1)
      |> with_spread_km()
      |> DF.filter(spread_km > 1)

    IO.puts("""

    Same station id at places more than 1 km apart in different files (each file consistent): \
    #{DF.n_rows(across)} station ids (#{across |> DF.filter(orgs > 1) |> DF.n_rows()} across organisations)
    """)
  end

  defp with_coordinates(df), do: DF.filter(df, not is_nil(lon) and not is_nil(lat) and not (lon == 0.0 and lat == 0.0))

  defp with_spread_km(df) do
    DF.mutate(df,
      spread_km:
        pow(
          pow((max_lat - min_lat) * 111.32, 2) +
            pow((max_lon - min_lon) * 111.32 * cos((max_lat + min_lat) * ^(:math.pi() / 360)), 2),
          0.5
        )
    )
  end

  defp org_combinations(df, key) do
    df
    |> DF.distinct([key, "org"])
    |> DF.to_rows()
    |> Enum.group_by(& &1[key], & &1["org"])
    |> Enum.frequencies_by(fn {_, orgs} -> orgs |> Enum.sort() |> Enum.join(" + ") end)
  end

  defp id_set(df), do: df["id_pdc_itinerance"] |> Series.to_list() |> MapSet.new()

  defp sum(df, column), do: Series.sum(df[column]) || 0

  defp section(title), do: IO.puts("\n\n########## #{title}\n")

  defp print_top(frequencies, title) do
    IO.puts(title)

    frequencies
    |> Enum.sort_by(fn {key, count} -> {-count, key} end)
    |> Enum.take(12)
    |> Enum.each(fn {key, count} -> IO.puts("  #{count}\t#{key}") end)
  end
end

StationConsistency.run(System.argv())
