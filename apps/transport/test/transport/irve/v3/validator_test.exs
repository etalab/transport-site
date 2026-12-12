defmodule Transport.IRVE.V3.ValidatorTest do
  use ExUnit.Case, async: true
  alias Explorer.DataFrame

  alias Transport.IRVE.V3.{
    DynamicFixtureGenerator,
    Report,
    StaticFixtureGenerator,
    TarifsFixtureGenerator,
    Validator
  }

  # Valid files for the 3 roles.
  defp valid_bodies do
    statique = StaticFixtureGenerator.generate(seed: 7, stations: 20, networks: 3)

    %{
      statique: StaticFixtureGenerator.to_csv(statique),
      dynamique: statique |> DynamicFixtureGenerator.generate() |> DynamicFixtureGenerator.to_csv(),
      tarifs: statique |> TarifsFixtureGenerator.generate() |> TarifsFixtureGenerator.to_csv()
    }
  end

  test "the generated files are valid, and described by their checksum" do
    for {role, body} <- valid_bodies() do
      report = Validator.validate(role, body)

      assert Report.valid?(report)
      assert report.sha256 == :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
      assert report.schema_version == "v3.0.0-alpha.1"
    end
  end

  describe "file-level errors" do
    defp validate_dynamique(body), do: Validator.validate(:dynamique, body)

    defp header, do: DynamicFixtureGenerator.field_names()

    test "not UTF-8" do
      body = Enum.join(header(), ",") <> "\n\xFF\n"
      assert %{file_errors: [%{code: "encoding"}], checks: nil} = validate_dynamique(body)
    end

    # Explorer strips the BOM: this pins it, so that a change on its side does not go unnoticed.
    test "a UTF-8 BOM is accepted" do
      assert %{file_errors: []} = validate_dynamique("\uFEFF" <> valid_bodies().dynamique)
    end

    test "no rows" do
      assert validate_dynamique(Enum.join(header(), ",") <> "\n").file_errors == [%{code: "empty"}]
    end

    test "missing and unexpected columns" do
      body = Enum.join(["extra" | header() -- ["etat_pdc"]], ",") <> "\n"
      assert validate_dynamique(body).file_errors == [%{code: "header", missing: ["etat_pdc"], unexpected: ["extra"]}]
    end

    test "columns in another order" do
      body = Enum.join(Enum.reverse(header()), ",") <> "\n"
      assert validate_dynamique(body).file_errors == [%{code: "header_order"}]
    end

    test "semicolon delimiter" do
      body = Enum.join(header(), ";") <> "\n"

      assert validate_dynamique(body).file_errors == [
               %{code: "header", missing: header(), unexpected: [body |> String.trim()]}
             ]
    end
  end

  test "the report is written as a manifest and a Parquet file, keeping not evaluated checks" do
    dir = Path.join(System.tmp_dir!(), Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(dir) end)

    body =
      StaticFixtureGenerator.generate(seed: 7, stations: 20, networks: 3)
      |> List.update_at(0, &%{&1 | "nb_pdc" => nil})
      |> StaticFixtureGenerator.to_csv()

    report = Validator.validate(:statique, body)
    :ok = Report.write!(report, dir)

    manifest = dir |> Path.join("manifest.json") |> File.read!() |> Jason.decode!()

    assert manifest["role"] == "statique"
    assert manifest["sha256"] == report.sha256
    assert manifest["counts"]["nb_pdc:required"] == %{"errors" => 1, "not_evaluated" => 0}
    assert manifest["counts"]["nb_pdc:minimum"] == %{"errors" => 0, "not_evaluated" => 1}

    assert DataFrame.from_parquet!(Path.join(dir, "checks.parquet")) |> DataFrame.to_columns() ==
             DataFrame.to_columns(report.checks)

    assert_raise File.Error, ~r/file already exists/, fn -> Report.write!(report, dir) end
  end
end
