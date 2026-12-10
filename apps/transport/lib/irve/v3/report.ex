defmodule Transport.IRVE.V3.Report do
  @moduledoc """
  Result of the IRVE v3 validation of one file:

  - `role` (`:statique`, `:dynamique` or `:tarifs`), `sha256`, `schema_version` and `n_rows` of the file;
  - `file_errors`: if any, the rows were not checked and `checks` is `nil`;
  - `checks`: a data frame with one boolean column per `field:rule` code, row i being the i-th row of the file
    (`true` passes, `false` fails, `nil` not evaluated). It holds no copy of the data: the checksum allows
    going back to the file for samples.

  Written as `manifest.json` (everything but the checks, plus counts per code) and `checks.parquet`.
  Booleans with nils are stored as bits in Parquet, and compress to almost nothing when uniform.
  """

  alias Explorer.{DataFrame, Series}

  @enforce_keys [:role, :sha256, :schema_version]
  defstruct [:role, :sha256, :schema_version, :n_rows, :checks, file_errors: []]

  def valid?(%__MODULE__{file_errors: file_errors} = report) do
    file_errors == [] and Enum.all?(counts(report), fn {_code, count} -> count.errors == 0 end)
  end

  @doc """
  Errors and not evaluated rows, for every code (codes without errors included, to keep the report exhaustive).
  """
  def counts(%__MODULE__{checks: nil}), do: %{}

  def counts(%__MODULE__{checks: checks}) do
    Map.new(DataFrame.names(checks), fn code ->
      {code, %{errors: checks[code] |> Series.not() |> Series.sum(), not_evaluated: Series.nil_count(checks[code])}}
    end)
  end

  def manifest(%__MODULE__{} = report) do
    report |> Map.take([:role, :sha256, :schema_version, :n_rows, :file_errors]) |> Map.put(:counts, counts(report))
  end

  @doc """
  Writes the report into `dir`, which must not exist yet, so that it never mixes files of different runs.
  The files are written in a temporary sibling directory, renamed to `dir` at the end.
  """
  def write!(%__MODULE__{} = report, dir) do
    if File.exists?(dir), do: raise(File.Error, reason: :eexist, action: "write report to", path: dir)

    tmp = "#{dir}.#{System.unique_integer([:positive])}.tmp"
    File.mkdir_p!(tmp)
    File.write!(Path.join(tmp, "manifest.json"), report |> manifest() |> Jason.encode!(pretty: true))
    if report.checks, do: DataFrame.to_parquet!(report.checks, Path.join(tmp, "checks.parquet"), compression: :zstd)
    File.rename!(tmp, dir)
  end
end
