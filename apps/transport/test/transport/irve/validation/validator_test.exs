defmodule Transport.IRVE.ValidatorTest do
  @moduledoc """
  This modules does high-level tests of the IRVE Validator module.
  There are more tests:
  - In the Transport.IRVE.Validator.DataFrameValidationTest module,
  - And primitives are tested in Transport.DataFrame.Validation.PrimitivesTest.
  """

  use ExUnit.Case, async: true

  test "validate_and_summarize/1 returns a valid summary and the validated frame for a valid file" do
    csv_content = [DB.Factory.IRVE.generate_row()] |> DB.Factory.IRVE.to_csv_body()

    {summary, validated_df} = Transport.IRVE.Validator.validate_and_summarize(csv_content)

    assert %Transport.IRVE.Validator.Summary{
             valid: true,
             valid_row_count: 1,
             invalid_row_count: 0,
             total_row_count: 1,
             file_level_errors: [],
             column_errors: %{},
             error_samples: [],
             warnings: %{},
             warning_samples: [],
             encodings: %{"UTF-8" => 1}
           } == summary

    assert %Explorer.DataFrame{} = validated_df
  end

  test "a ZIP file is reported as a file-level error" do
    assert {%{valid: false, file_level_errors: [message]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize("PK\x03\x04" <> "some content")

    assert message =~ "content is likely to be a zip file"
  end

  test "a non-CSV file is reported as a file-level error" do
    assert {%{valid: false, file_level_errors: ["the content is likely not a CSV file (extension is .pdf)"]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize("non-csv-content", ".pdf")
  end

  test "A schema V1 file is reported as a file-level error" do
    v1_like_row =
      DB.Factory.IRVE.generate_row()
      |> Map.put("n_operateur", Map.get(DB.Factory.IRVE.generate_row(), "nom_operateur"))
      |> Map.delete("nom_operateur")

    csv_content = [v1_like_row] |> DB.Factory.IRVE.to_csv_body()

    assert {%{valid: false, file_level_errors: ["looks like a v1 irve"]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "A file without id_pdc_itinerance is reported as a file-level error" do
    v1_like_row =
      DB.Factory.IRVE.generate_row()
      |> Map.put("id_pdc", Map.get(DB.Factory.IRVE.generate_row(), "id_pdc_itinerance"))
      |> Map.delete("id_pdc_itinerance")

    csv_content = [v1_like_row] |> DB.Factory.IRVE.to_csv_body()

    assert {%{valid: false, file_level_errors: ["content has no id_pdc_itinerance in first line"]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "A file with a tabulation as separator is reported as a file-level error" do
    csv_content =
      [DB.Factory.IRVE.generate_row()]
      |> CSV.encode(separator: ?\t, delimiter: "\n", headers: true)
      |> Enum.join()

    assert {%{valid: false, file_level_errors: ["unsupported column separator \t"]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "A single-column file with no detectable separator is reported as a file-level error" do
    assert {%{valid: false, file_level_errors: [message]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize("id_pdc_itinerance\nFRPAN99E12345678")

    assert message =~ "could not hint header separator"
  end

  test "A Latin-1-encoded file should be considered valid & its data transcoded to UTF-8" do
    # `é` is encoded differently in UTF-8 vs Latin-1, allowing us to verify transcoding
    # `€` doesn't exist in Latin-1, so we use `EUR` instead
    row =
      DB.Factory.IRVE.generate_row(%{
        "nom_station" => "Ma station accentuée",
        "tarification" => "2,50 EUR / 30min puis 0,025 EUR / minute"
      })

    latin1_content = [row] |> DB.Factory.IRVE.to_csv_body() |> :unicode.characters_to_binary(:utf8, :latin1)
    # sanity check that we actually have Latin-1 byte for the accent
    assert latin1_content =~ <<"Ma station accentu", 0xE9, "e">>

    assert {%{valid: true, warnings: %{"has_non_utf8_characters" => 1}, encodings: %{"windows-1252" => 1}}, _} =
             Transport.IRVE.Validator.validate_and_summarize(latin1_content)
  end

  test "A file with a semicolon as separator should be validated correctly" do
    csv_content =
      [DB.Factory.IRVE.generate_row()]
      |> CSV.encode(separator: ?;, headers: true)
      |> Enum.join()

    assert {%{valid: true}, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "A file with a missing optional column should be validated correctly" do
    csv_content =
      [
        DB.Factory.IRVE.generate_row() |> Map.delete("tarification")
      ]
      |> DB.Factory.IRVE.to_csv_body()

    assert {%{valid: true}, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "A file with a faulty boolean should be validated correctly" do
    csv_content =
      [
        DB.Factory.IRVE.generate_row(%{"prise_type_ef" => "VRAI"})
      ]
      |> DB.Factory.IRVE.to_csv_body()

    assert {%{valid: true}, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "validate_and_summarize/1 reports column errors and caps error samples to 5 per column" do
    # 10 rows with invalid puissance_nominale, 1 row with invalid nbre_pdc (valid puissance_nominale)
    invalid_puissance_rows = for _ <- 1..10, do: DB.Factory.IRVE.generate_row(%{"puissance_nominale" => "not-a-number"})
    invalid_nbre_pdc_row = DB.Factory.IRVE.generate_row(%{"nbre_pdc" => "not-a-number"})
    csv_content = (invalid_puissance_rows ++ [invalid_nbre_pdc_row]) |> DB.Factory.IRVE.to_csv_body()

    {summary, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)

    assert summary.valid == false
    assert summary.valid_row_count == 0
    assert summary.invalid_row_count == 11
    assert summary.column_errors == %{"puissance_nominale" => 10, "nbre_pdc" => 1}

    # 5 samples from puissance_nominale (capped) + 1 from nbre_pdc
    assert length(summary.error_samples) == 6

    assert summary.error_samples
           |> Enum.filter(&(&1.column == "puissance_nominale"))
           |> Enum.all?(&(&1.value == "not-a-number"))

    assert [%{column: "nbre_pdc", value: "not-a-number", id_pdc_itinerance: _}] =
             Enum.filter(summary.error_samples, &(&1.column == "nbre_pdc"))
  end

  test "validate_and_summarize/1 reports inverted lon/lat coordinates as a warning" do
    inverted_row =
      DB.Factory.IRVE.generate_row(%{
        "id_pdc_itinerance" => "FRPAN99E00000001",
        "coordonneesXY" => "[45.91914, -0.799141]"
      })

    valid_row = DB.Factory.IRVE.generate_row()
    csv_content = [inverted_row, valid_row] |> DB.Factory.IRVE.to_csv_body()

    {summary, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)

    assert summary.valid == true
    assert summary.column_errors == %{}
    assert summary.warnings == %{"lon_lat_inverted" => 1}

    assert summary.warning_samples == [
             %{id_pdc_itinerance: "FRPAN99E00000001", warning: "lon_lat_inverted", value: "[45.91914, -0.799141]"}
           ]
  end

  describe "encoding warnings" do
    defp windows_1252(text), do: :unicode.characters_to_binary(text, :utf8, :latin1)

    defp csv_with_station_names(names) do
      header_and_rows =
        names
        |> Enum.with_index(1)
        |> Enum.map(fn {_name, i} ->
          DB.Factory.IRVE.generate_row(%{"id_pdc_itinerance" => "FRPAN99E0000000#{i}", "nom_station" => "@#{i}@"})
        end)
        |> DB.Factory.IRVE.to_csv_body()

      # station names inserted as raw bytes, possibly not UTF-8
      names
      |> Enum.with_index(1)
      |> Enum.reduce(header_and_rows, fn {name, i}, acc -> String.replace(acc, "@#{i}@", name) end)
    end

    test "rows with bytes not in UTF-8 are reported, even next to UTF-8 rows or real `�`" do
      csv_content = csv_with_station_names(["Gare de Sète", windows_1252("Accès libre"), "Ancienne valeur �"])

      {summary, validated_df} = Transport.IRVE.Validator.validate_and_summarize(csv_content)

      # the other cells of each row are UTF-8 with accents (e.g. "Accès libre")
      assert Explorer.Series.to_list(validated_df["encodings"]) == [["UTF-8"], ["UTF-8", "windows-1252"], ["UTF-8"]]
      assert summary.encodings == %{"UTF-8" => 3, "windows-1252" => 1}
      assert summary.warnings == %{"has_non_utf8_characters" => 1}

      assert summary.warning_samples == [
               %{id_pdc_itinerance: "FRPAN99E00000002", warning: "has_non_utf8_characters", value: "Acc�s libre"}
             ]
    end

    test "rows with mojibake are reported" do
      csv_content = csv_with_station_names(["Gare de SÃ¨te", "Gare de Sète"])

      {summary, _} = Transport.IRVE.Validator.validate_and_summarize(csv_content)

      assert summary.warnings == %{"has_mojibake" => 1}

      assert summary.warning_samples == [
               %{id_pdc_itinerance: "FRPAN99E00000001", warning: "has_mojibake", value: "Gare de SÃ¨te"}
             ]
    end
  end

  test "validate_and_summarize/1 returns a normal summary with file_level_error: nil for a valid file" do
    csv_content = [DB.Factory.IRVE.generate_row()] |> DB.Factory.IRVE.to_csv_body()

    assert {%{valid: true, valid_row_count: 1, invalid_row_count: 0, file_level_errors: []}, _} =
             Transport.IRVE.Validator.validate_and_summarize(csv_content)
  end

  test "validate_and_summarize/1 returns an error summary instead of raising on a file-level error" do
    assert {%{
              valid: false,
              valid_row_count: nil,
              invalid_row_count: nil,
              total_row_count: nil,
              file_level_errors: [error_message],
              column_errors: %{},
              error_samples: []
            }, nil} = Transport.IRVE.Validator.validate_and_summarize("PK\x03\x04" <> "some content")

    assert error_message =~ "zip"
  end

  test "validate_and_summarize/1 returns a summary (no raise, no frame) on an unexpected downstream error" do
    Sentry.Test.start_collecting_sentry_reports()

    {result, log} =
      ExUnit.CaptureLog.with_log(fn -> Transport.IRVE.Validator.validate_and_summarize(missing_column_csv()) end)

    assert {%Transport.IRVE.Validator.Summary{
              valid: false,
              valid_row_count: nil,
              invalid_row_count: nil,
              total_row_count: nil,
              column_errors: %{},
              error_samples: [],
              file_level_errors: [message]
            }, nil} = result

    # marked as unexpected (vs a known schema-level problem) ...
    assert String.starts_with?(message, "Unexpected error: ")
    # ... and the full message also lists every available column, which is too brittle to assert on
    assert message =~ ~s|could not find column name "nom_station"|
    # ... and made visible
    assert log =~ "IRVE validation: unexpected error"
    assert [%Sentry.Event{}] = Sentry.Test.pop_sentry_reports()
  end

  test "validate_and_summarize!/2 raises on an unexpected downstream error" do
    assert_raise ArgumentError, ~r/could not find column name "nom_station"/, fn ->
      Transport.IRVE.Validator.validate_and_summarize!(missing_column_csv())
    end
  end

  test "a header with id_pdc_itinerance behind different separators is reported as a file-level error" do
    Sentry.Test.start_collecting_sentry_reports()
    message = ~s(ambiguous column separator, found "," and ";")

    assert {%{valid: false, file_level_errors: [^message]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize(ambiguous_separator_csv())

    assert {%{valid: false, file_level_errors: [^message]}, nil} =
             Transport.IRVE.Validator.validate_and_summarize!(ambiguous_separator_csv())

    assert [] = Sentry.Test.pop_sentry_reports()
  end

  # passes every file-level probe (has id_pdc_itinerance, comma-separated, .csv, v2 schema)
  # but a required column is missing, which blows up deeper in the validation pipeline
  defp missing_column_csv do
    [DB.Factory.IRVE.generate_row() |> Map.delete("nom_station")] |> DB.Factory.IRVE.to_csv_body()
  end

  # comma-separated columns followed by the whole header joined with semicolons (seen in the wild)
  defp ambiguous_separator_csv do
    [header, rows] =
      [DB.Factory.IRVE.generate_row()] |> DB.Factory.IRVE.to_csv_body() |> String.split("\r\n", parts: 2)

    header <> "," <> String.replace(header, ",", ";") <> "\r\n" <> rows
  end
end
