defmodule Transport.IRVE.Validator.EncodingProbeTest do
  use ExUnit.Case, async: true

  defp windows_1252(text), do: :unicode.characters_to_binary(text, :utf8, :latin1)

  # one column, one row per value
  defp rows(values), do: Enum.join(["nom" | values], "\n") <> "\n"

  defp column(body, name, n_rows) do
    body
    |> Transport.IRVE.Validator.EncodingProbe.row_warnings(",", n_rows)
    |> then(& &1[name])
    |> Explorer.Series.to_list()
  end

  test "clean UTF-8" do
    body = rows(["République", "Accès libre", "ascii"])

    assert column(body, "encodings", 3) == [["UTF-8"], ["UTF-8"], ["UTF-8"]]
    assert column(body, "warning_has_non_utf8_characters", 3) == [false, false, false]
    assert column(body, "warning_has_mojibake", 3) == [false, false, false]
  end

  test "Windows-1252 or Mac Roman (è, é), unknown when accents are already lost, UTF-8 for rows without accent" do
    body = rows([windows_1252("Accès libre 1") <> "\x80/kWh", "Acc\x8Fs r\x8Eserv\x8E", "Si?ge \x9B", "sans accent"])

    assert column(body, "encodings", 4) == [["windows-1252"], ["macintosh"], ["unknown"], ["UTF-8"]]
    assert column(body, "warning_has_non_utf8_characters", 4) == [true, true, true, false]
    assert column(body, "non_utf8_characters_value", 4) == ["Acc�s libre 1�/kWh", "Acc�s r�serv�", "Si?ge �", nil]
  end

  test "UTF-8 mixed with Windows-1252, in the same row or cell" do
    body =
      "nom,adresse\nRépublique,x\n" <> windows_1252("Accès libre,x\n") <> "République " <> windows_1252("Accès,x\n")

    assert column(body, "encodings", 3) == [["UTF-8"], ["windows-1252"], ["UTF-8", "windows-1252"]]
  end

  test "`�` is neither a UTF-8 accent next to Windows-1252, nor a byte that is not UTF-8" do
    body = rows([windows_1252("Accès") <> " �", "valeur perdue �"])

    assert column(body, "encodings", 2) == [["windows-1252"], ["UTF-8"]]
  end

  test "private-use chars already in the file are not taken for bytes that are not UTF-8" do
    body = rows(["\u{E0E8}", windows_1252("Accès")])

    assert column(body, "encodings", 2) == [["UTF-8"], ["windows-1252"]]
    assert column(body, "non_utf8_characters_value", 2) == [nil, "Acc�s"]
  end

  test "a quoted cell over several lines stays one row" do
    body = "nom,adresse\n\"ligne 1\n" <> windows_1252("Accès\",x\n") <> "autre,y\n"

    assert column(body, "encodings", 2) == [["windows-1252"], ["UTF-8"]]
  end

  test "the header is not a row" do
    assert column(windows_1252("réf\n") <> "x\n", "encodings", 1) == [["UTF-8"]]
  end

  test "mojibake inside valid UTF-8, read back once or twice as Windows-1252, or as Mac Roman" do
    # € read back as latin-1 leaves a C1 control
    body = rows(["RÃ©publique", "RÃƒÂ©publique", "R√©publique", "1â\u0082¬/kWh", "Réservé"])

    assert column(body, "warning_has_mojibake", 5) == [true, true, true, true, false]
    assert column(body, "mojibake_value", 5) == ["RÃ©publique", "RÃƒÂ©publique", "R√©publique", "1â\u0082¬/kWh", nil]
    assert column(body, "encodings", 5) == List.duplicate(["UTF-8"], 5)
  end

  test "mojibake in a file that is not UTF-8" do
    body = rows(["RÃ©publique", windows_1252("Accès")])

    assert column(body, "warning_has_mojibake", 2) == [true, false]
    assert column(body, "encodings", 2) == [["UTF-8"], ["windows-1252"]]
  end
end
