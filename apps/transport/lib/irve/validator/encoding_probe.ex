defmodule Transport.IRVE.Validator.EncodingProbe do
  @moduledoc """
  Detects encoding problems on the raw bytes of an IRVE file, row by row, before
  `Transport.IRVE.Transcoder.ensure_utf8/1` hides them:
  - encodings other than UTF-8 (Windows-1252 or Mac Roman), possibly mixed with UTF-8 in the same row;
  - mojibake inside valid UTF-8 (`é` saved as `Ã©` or `√©`, possibly several times over).

  Guarantee, both ways: a row's `encodings` is `["UTF-8"]` if and only if its bytes are valid UTF-8 (pure ASCII
  included). Everything else is a best guess: which other encoding, whether UTF-8 text is also there, and mojibake.
  The header is not a row: bytes that are not UTF-8 there are not reported.

  Why: published IRVE files with broken accents went unreported and ended up in the consolidated file, see
  https://github.com/transportdatagouvfr/consolidation-irve-data-quality/issues/14 and
  https://github.com/transportdatagouvfr/consolidation-irve-data-quality/issues/16. Telling producers what
  is wrong is hard: a file can mix encodings within a row, and mojibake is valid UTF-8. This module names the
  encodings found and points at the first affected cell, so the warning can be acted upon.
  """

  @windows_1252 "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008DŽ\u008F\u0090‘’“”•–—˜™š›œ\u009DžŸ" <> List.to_string(Enum.to_list(0xA0..0xFF))
  # includes the Apple logo (U+F8FF, byte 0xF0), invisible in most fonts
  @mac_roman "ÄÅÇÉÑÖÜáàâäãåçéèêëíìîïñóòôöõúùûü†°¢£§•¶ß®©™´¨≠ÆØ∞±≤≥¥µ∂∑∏π∫ªºΩæø" <>
               "¿¡¬√ƒ≈∆«»… ÀÃÕŒœ–—“”‘’÷◊ÿŸ⁄€‹›ﬁﬂ‡·‚„‰ÂÊÁËÈÍÎÏÌÓÔÒÚÛÙıˆ˜¯˘˙˚¸˝˛ˇ"
  # byte => char for 0x80-0xFF, by IANA charset name; Windows-1252 tried first as far more common
  @decode (for {encoding, chars} <- [{"windows-1252", @windows_1252}, {"macintosh", @mac_roman}] do
             chars = String.to_charlist(chars)
             if length(chars) != 128, do: raise("#{encoding}: #{length(chars)} chars, expected 128")
             {encoding, Map.new(Enum.zip(0x80..0xFF, chars))}
           end)
  # char => byte; for Windows-1252, C1 controls (as left by an earlier latin-1 decoding) also map to themselves
  @ascii Map.new(0..0x7F, &{&1, &1})
  @encode [
    windows_1252:
      @ascii
      |> Map.merge(Map.new(0x80..0x9F, &{&1, &1}))
      |> Map.merge(Map.new(Map.new(@decode)["windows-1252"], fn {b, c} -> {c, b} end)),
    mac_roman: Map.merge(@ascii, Map.new(Map.new(@decode)["macintosh"], fn {b, c} -> {c, b} end))
  ]
  # non-ASCII chars expected in French IRVE text
  @french "àâäçéèêëîïôöùûüÿœæÀÂÄÇÉÈÊËÎÏÔÖÙÛÜŸŒÆ€’‘“”–—…°«»² "
  @french_run Regex.compile!("^[#{@french}]+$", "u")
  @plausible_fix Regex.compile!("^[a-zA-Z#{@french}]+$", "u")

  @doc """
  Columns to add to the frame of `n_rows` rows read from `ensure_utf8(body)` with `delimiter` (same rows, as
  delimiters, quotes and line breaks are ASCII and left untouched by transcoding):
  - `encodings`: the encodings of the row, among `"UTF-8"`, `"windows-1252"`, `"macintosh"` (Mac Roman), and
    `"unknown"` (not UTF-8, but neither decodes to French). Two of them mean a mixed row. Except `"unknown"`, these
    are IANA charset names, usable with e.g. `iconv -f`: https://www.iana.org/assignments/character-sets/character-sets.xhtml
    A row without any accent is `["UTF-8"]`, even in a Windows-1252 file.
  - `warning_has_non_utf8_characters`: `encodings != ["UTF-8"]`, and `non_utf8_characters_value` the first
    such cell of the row, each run of bytes that are not UTF-8 shown as `�`;
  - `warning_has_mojibake`: the row contains mojibake, and `mojibake_value` its first such cell.
  """
  def row_warnings(body, delimiter, n_rows) do
    valid? = String.valid?(body)
    # String.chunk/2 is slow on big files: skipped for the common case
    chunks = if valid?, do: [body], else: String.chunk(body, :valid)
    valid_text = chunks |> Enum.filter(&String.valid?/1) |> Enum.join("\n")
    {text, non_utf8} = if valid?, do: {body, nil}, else: escape(chunks, valid_text)
    # mojibake runs are only letters and non-ASCII chars: no regex metacharacter to escape
    runs = mojibake_runs(valid_text)
    mojibake = if runs != [], do: Enum.join(runs, "|")
    cells = if non_utf8 || mojibake, do: read_cells(text, delimiter, n_rows), else: []

    {non_utf8?, non_utf8_value} = first_hit(cells, non_utf8, n_rows)
    {mojibake?, mojibake_value} = first_hit(cells, mojibake, n_rows)
    encodings = row_encodings(cells, non_utf8, non_utf8?, n_rows)

    Explorer.DataFrame.new(
      encodings: Explorer.Series.from_list(encodings, dtype: {:list, :category}),
      warning_has_non_utf8_characters: Explorer.Series.from_list(Enum.map(encodings, &(&1 != ["UTF-8"]))),
      non_utf8_characters_value:
        if(non_utf8, do: Explorer.Series.re_replace(non_utf8_value, non_utf8, "�"), else: non_utf8_value),
      warning_has_mojibake: mojibake?,
      mojibake_value: mojibake_value
    )
  end

  # Each byte that is not UTF-8 becomes `base + byte`, a private-use char absent from the file: the guarantee holds
  # even for files already containing `�`. Returns the escaped text, and a pattern (PCRE and Polars) matching them.
  defp escape(chunks, valid_text) do
    pattern = fn base -> "[\\x{#{Integer.to_string(base + 0x80, 16)}}-\\x{#{Integer.to_string(base + 0xFF, 16)}}]+" end
    base = Enum.find(0xE000..0xF700//0x100, &(not Regex.match?(Regex.compile!(pattern.(&1), "u"), valid_text)))
    escape_chunk = fn chunk -> for <<b <- chunk>>, into: "", do: <<base + b::utf8>> end
    {Enum.map_join(chunks, &if(String.valid?(&1), do: &1, else: escape_chunk.(&1))), pattern.(base)}
  end

  defp read_cells(text, delimiter, n_rows) do
    {:ok, df} = Explorer.DataFrame.load_csv(text, infer_schema_length: 0, delimiter: delimiter)
    # a mismatch would put warnings on the wrong rows
    ^n_rows = Explorer.DataFrame.n_rows(df)
    Enum.map(Explorer.DataFrame.names(df), &Explorer.Series.fill_missing(df[&1], ""))
  end

  # whether any cell of the row matches, and the first one
  defp first_hit(_cells, nil, n_rows), do: {Explorer.Series.from_list(List.duplicate(false, n_rows)), nils(n_rows)}

  defp first_hit(cells, pattern, n_rows) do
    hits = Enum.map(cells, &Explorer.Series.re_contains(&1, pattern))

    {Enum.reduce(hits, &Explorer.Series.or/2),
     hits |> Enum.zip_with(cells, &Explorer.Series.select(&1, &2, nils(n_rows))) |> Explorer.Series.coalesce()}
  end

  defp nils(n_rows), do: Explorer.Series.from_list(List.duplicate(nil, n_rows), dtype: :string)

  defp row_encodings(_cells, nil, _non_utf8?, n_rows), do: List.duplicate(["UTF-8"], n_rows)

  # only rows with bytes that are not UTF-8 are decoded back and guessed
  defp row_encodings(cells, non_utf8, non_utf8?, n_rows) do
    regex = Regex.compile!(non_utf8, "u")

    cells
    |> Enum.intersperse("\n")
    |> Explorer.Series.format()
    |> then(&Explorer.Series.select(non_utf8?, &1, nils(n_rows)))
    |> Explorer.Series.to_list()
    |> Enum.map(&guess_encodings(&1, regex))
  end

  defp guess_encodings(nil, _regex), do: ["UTF-8"]

  defp guess_encodings(row, regex) do
    invalid = for [run] <- Regex.scan(regex, row), do: unescape(run)
    # next to invalid bytes, only French UTF-8 counts (not e.g. "�" left by an earlier conversion)
    utf8? = Regex.scan(~r/[^\x00-\x7F]+/u, String.replace(row, regex, "\n")) |> Enum.any?(&(hd(&1) =~ @french_run))
    if(utf8?, do: ["UTF-8"], else: []) ++ [other_encoding(invalid)]
  end

  defp unescape(run), do: for(<<c::utf8 <- run>>, into: "", do: <<rem(c, 0x100)>>)

  # first encoding in which all the invalid runs decode to French
  defp other_encoding(invalid) do
    Enum.find_value(@decode, "unknown", fn {encoding, table} ->
      if Enum.all?(invalid, &(decode(&1, table) =~ @french_run)), do: encoding
    end)
  end

  defp decode(bytes, table), do: for(<<b <- bytes>>, into: "", do: <<table[b]::utf8>>)

  # runs that re-decode as French once encoded back to Windows-1252/Mac Roman bytes, as many times as needed
  defp mojibake_runs(text) do
    for [run] <- Regex.scan(~r/[a-zA-Z]?[^\x00-\x7F]{2,}/u, text),
        unwound = unwind(run),
        unwound != run,
        String.normalize(unwound, :nfc) =~ @plausible_fix,
        uniq: true,
        do: run
  end

  defp unwind(s) do
    Enum.find_value(@encode, s, fn {_, table} ->
      bytes = s |> String.to_charlist() |> Enum.map(&table[&1])
      if Enum.all?(bytes) and String.valid?(:erlang.list_to_binary(bytes)), do: unwind(:erlang.list_to_binary(bytes))
    end)
  end
end
