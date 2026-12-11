defmodule Transport.IRVE.Validator do
  @moduledoc """
  Central entry point for IRVE file validation (currently working on `DataFrame`).
  Use main function `validate_and_summarize/1` to get a summary of the validation and the validated DataFrame.
  The validated DataFrame is not casted to the schema dtypes, but contains:
  - the original columns, as strings (uncasted)
  - additional columns for each field, indicating if the value is valid or not
  - a `check_row_valid` column indicating if the row is valid or not
  - additional columns for warnings, indicating if the value is valid but has a warning
  - corrected values for some fields (e.g. inverted coordinates, missing optional columns, etc.)
  """

  require Logger

  @unexpected_error_prefix "Unexpected error: "

  def compute_validation(%Explorer.DataFrame{} = df) do
    schema = Transport.IRVE.StaticIRVESchema.schema_content()

    df
    |> Transport.IRVE.Validator.DataFrameValidation.setup_computed_field_validation_columns(schema)
    |> Transport.IRVE.Validator.DataFrameValidation.setup_computed_row_validation_column()
    |> Transport.IRVE.Validator.DataFrameValidation.setup_warning_columns_and_correct_data()
  end

  @doc """
  Says from the dataframe output of compute_validation/1 if all rows are valid.
  """
  def full_file_valid?(%Explorer.DataFrame{} = df) do
    df["check_row_valid"]
    |> Explorer.Series.all?()
  end

  @doc """
  Produces a human-actionable summary from the validated DataFrame returned by `compute_validation/1`.
  Still an Elixir map, but the content should allow someone to know how to correct an invalid file.

  Returns a map with:
  - `valid` - whether the file is fully valid
  - `valid_row_count` - number of valid rows
  - `invalid_row_count` - number of invalid rows
  - `column_errors` - map of field name => number of invalid rows for that column (only columns with at least one error)
  - `error_samples` - up to 5 sample errors per errored column, each with `id_pdc_itinerance`, `column`, and `value`
  - `encodings` - map of encoding => number of rows using it (a mixed row counts for each), when known
  """
  def summarize(%Explorer.DataFrame{} = df) do
    {valid_count, invalid_count} = summarize_total_counts(df)
    column_errors = summarize_column_errors(df)
    error_samples = error_samples(df, column_errors)
    warnings = summarize_warnings(df)

    %Transport.IRVE.Validator.Summary{
      valid: invalid_count == 0,
      valid_row_count: valid_count,
      invalid_row_count: invalid_count,
      total_row_count: valid_count + invalid_count,
      file_level_errors: [],
      column_errors: column_errors,
      error_samples: error_samples,
      warnings: warnings,
      warning_samples: warning_samples(df, warnings),
      encodings: summarize_encodings(df)
    }
  end

  # only set by `validate_and_summarize/2`, which has the raw body
  defp summarize_encodings(df) do
    if "encodings" in Explorer.DataFrame.names(df),
      do: df["encodings"] |> Explorer.Series.to_list() |> List.flatten() |> Enum.frequencies(),
      else: %{}
  end

  @doc """
  The main entry point for IRVE validation: turns a raw file `body` into a
  `{%Summary{}, validated DataFrame | nil}` tuple.
  Used by on demand validation as well as the consolidation pipeline.

  If you want to call a strict validator (no preprocessing, no file-level error handling),
  or want to have access to line by line details, use `compute_validation/1` instead,
  as this function doesn’t output the whole validation report, only a summary.

  Known file-level problems (zip, wrong format, v1 schema, …) are detected up-front by
  `Transport.IRVE.Static.Probes.file_level_errors/2` and reported in `file_level_errors`.
  In this case, `valid_row_count`, `invalid_row_count`, `column_errors`, and
  `error_samples` are all `nil`/empty as the file was not processed at all.

  Unexpected errors anywhere in the pipeline are also caught, logged, sent to Sentry and reported in
  `file_level_errors`, prefixed with `#{@unexpected_error_prefix}` to tell them apart.
  Use `validate_and_summarize!/2` to let them raise instead.

  In case of known or unknown file-level errors, the second element of the returned tuple is `nil`.
  """
  def validate_and_summarize(body, extension \\ ".csv") do
    validate_and_summarize!(body, extension)
  rescue
    error ->
      Logger.error("IRVE validation: unexpected error\n" <> Exception.format(:error, error, __STACKTRACE__))
      Sentry.capture_exception(error, stacktrace: __STACKTRACE__)
      {summary_with_file_level_errors([@unexpected_error_prefix <> Exception.message(error)]), nil}
  end

  @doc """
  Same as `validate_and_summarize/2`, but unexpected errors raise. Used by the consolidation, which reports
  every unexpected error of a resource the same way (see `Transport.IRVE.Consolidation.process_or_rescue/2`).
  """
  def validate_and_summarize!(body, extension \\ ".csv") do
    # Known problem: whole file is loaded in memory, no streaming.
    # We could change that by having probes use only the first lines,
    # stream the utf8 conversion,
    # and finally cast to a dataframe in a streaming way (Explorer.DataFrame.from_csv/2 supports streaming).

    # TODO: wrong delimiter is silently fixed, should send a file-level warning instead
    case Transport.IRVE.Static.Probes.file_level_errors(body, extension) do
      [] ->
        utf8_body = Transport.IRVE.Transcoder.ensure_utf8(body)
        df = utf8_body |> Transport.IRVE.Processing.read_as_uncasted_data_frame() |> compute_validation()

        # encoding problems are hidden once transcoded: detected on the raw body
        validated_df =
          body
          |> Transport.IRVE.Validator.EncodingProbe.row_warnings(
            Transport.IRVE.DataFrame.guess_delimiter!(utf8_body),
            Explorer.DataFrame.n_rows(df)
          )
          |> then(&Explorer.DataFrame.concat_columns(df, &1))

        {summarize(validated_df), validated_df}

      file_level_errors ->
        {summary_with_file_level_errors(file_level_errors), nil}
    end
  end

  defp summary_with_file_level_errors(file_level_errors) do
    %Transport.IRVE.Validator.Summary{
      valid: false,
      valid_row_count: nil,
      invalid_row_count: nil,
      total_row_count: nil,
      file_level_errors: file_level_errors,
      column_errors: %{},
      error_samples: [],
      warnings: %{},
      warning_samples: [],
      encodings: %{}
    }
  end

  @max_samples_per_group 5

  # Maps each warning to the raw input column (not immediately constructed from the warning name)
  @warning_value_columns %{
    "lon_lat_inverted" => "coordonneesXY",
    "has_non_utf8_characters" => "non_utf8_characters_value",
    "has_mojibake" => "mojibake_value"
  }

  defp summarize_warnings(df) do
    warnings = Explorer.DataFrame.select(df, &String.starts_with?(&1, "warning_"))

    warnings
    |> Explorer.DataFrame.names()
    |> Map.new(fn col -> {String.replace_prefix(col, "warning_", ""), Explorer.Series.sum(warnings[col])} end)
    |> Map.reject(fn {_name, count} -> count == 0 end)
  end

  defp warning_samples(df, warnings) do
    warnings
    |> Enum.flat_map(fn {warning_name, _count} ->
      value_col = Map.fetch!(@warning_value_columns, warning_name)

      df
      |> Explorer.DataFrame.filter_with(& &1["warning_#{warning_name}"])
      |> take_samples(value_col, :warning, warning_name)
    end)
  end

  defp summarize_total_counts(df) do
    valid_count = df["check_row_valid"] |> Explorer.Series.sum()
    invalid_count = Explorer.DataFrame.n_rows(df) - valid_count
    {valid_count, invalid_count}
  end

  defp summarize_column_errors(df) do
    Transport.IRVE.StaticIRVESchema.field_names_list()
    |> Enum.map(fn field_name -> {field_name, "check_column_#{field_name}_valid"} end)
    |> Enum.flat_map(fn {field_name, check_col} ->
      error_count = df[check_col] |> Explorer.Series.not() |> Explorer.Series.sum()
      if error_count > 0, do: [{field_name, error_count}], else: []
    end)
    |> Map.new()
  end

  defp error_samples(df, column_errors) do
    column_errors
    |> Enum.flat_map(fn {field_name, _error_count} ->
      df
      |> Explorer.DataFrame.filter_with(&Explorer.Series.not(&1["check_column_#{field_name}_valid"]))
      |> take_samples(field_name, :column, field_name)
    end)
  end

  defp take_samples(df, value_col, tag_key, name) do
    df
    |> Explorer.DataFrame.select(["id_pdc_itinerance", value_col])
    |> Explorer.DataFrame.head(@max_samples_per_group)
    |> Explorer.DataFrame.to_rows()
    |> Enum.map(fn row ->
      %{:id_pdc_itinerance => row["id_pdc_itinerance"], tag_key => name, :value => row[value_col]}
    end)
  end
end
