defmodule Transport.IRVE.V3.Validator do
  @moduledoc """
  Entry point of the IRVE v3 validator, side by side with the v2 one (`Transport.IRVE.Validator`), which it
  leaves untouched. Validates one of the 3 files of the v3 data model against its vendored schema.

  Data model (3 files, keys, diagram): https://github.com/etalab/schema-irve/blob/v3.0.0-alpha.1/docs/note-conception-irve-v3.md#2-modèle-de-données
  """

  alias Explorer.DataFrame
  alias Transport.IRVE.V3.{FieldChecks, Reader, Report}

  @schemas %{
    statique: "schema-irve-statique-v3.json",
    dynamique: "schema-irve-dynamique-v3.json",
    tarifs: "schema-irve-tarifs-v3.json"
  }

  @doc """
  Validates the content of a file of the given role (`:statique`, `:dynamique` or `:tarifs`) into a `Report`.
  """
  def validate(role, body) when is_binary(body) do
    schema = schema(role)
    sha256 = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
    report = %Report{role: role, sha256: sha256, schema_version: schema["version"]}

    case Reader.read(body, Enum.map(schema["fields"], & &1["name"])) do
      {:ok, df} -> %{report | n_rows: DataFrame.n_rows(df), checks: df |> FieldChecks.run(schema) |> DataFrame.new()}
      {:error, file_errors} -> %{report | file_errors: file_errors}
    end
  end

  def roles, do: Map.keys(@schemas)

  def schema(role), do: Transport.CachedFiles.read_json(Map.fetch!(@schemas, role))
end
