# Validates one IRVE v3 file (statique, dynamique or tarifs) and prints the file-level errors and error counts
# per code. `--out` (optional, a directory that must not exist) receives the full report: `manifest.json`
# and `checks.parquet`. Exits with 1 if the file is invalid.
#
# mix run --no-start scripts/irve/v3/validate.exs statique irve.csv --out report

alias Transport.IRVE.V3.{Report, Validator}

roles = Map.new(Validator.roles(), &{to_string(&1), &1})

{opts, args} = OptionParser.parse!(System.argv(), strict: [out: :string])

{role, path} =
  case args do
    [role, path] when is_map_key(roles, role) ->
      {roles[role], path}

    _ ->
      IO.puts(:stderr, "usage: validate.exs <#{Enum.join(Map.keys(roles), "|")}> <file> [--out dir]")
      System.halt(2)
  end

report = Validator.validate(role, File.read!(path))
if opts[:out], do: Report.write!(report, opts[:out])

IO.puts("#{report.role} (#{report.schema_version}, #{report.n_rows || "?"} rows, sha256 #{report.sha256})")
for error <- report.file_errors, do: IO.puts("  file error: #{inspect(error)}")

for {code, %{errors: errors}} <- Enum.sort(Report.counts(report)),
    errors > 0,
    do: IO.puts("  #{code}: #{errors} error(s)")

if Report.valid?(report), do: IO.puts("valid"), else: System.halt(1)
