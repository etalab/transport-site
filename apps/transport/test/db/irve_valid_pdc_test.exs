defmodule DB.IRVEValidPDCTest do
  use ExUnit.Case, async: true

  @moduledoc """
  This module is mostly empty as the behaviours of DB.IRVEValidPDC and DB.IRVEValidFile
  are already tested through Transport.IRVE.DatabaseImporter.
  """

  test "all IRVE static schema fields are present" do
    official_schema_fields = Transport.IRVE.StaticIRVESchema.field_names_list()
    ecto_schema_fields = DB.IRVEValidPDC.__schema__(:fields) |> Enum.map(&Atom.to_string/1)

    assert official_schema_fields -- ["coordonneesXY"] ==
             ecto_schema_fields --
               [
                 "id",
                 "irve_valid_file_id",
                 "inserted_at",
                 "updated_at",
                 "longitude",
                 "latitude",
                 "consolidated_is_lon_lat_correct"
               ]
  end

  test "raw_data_to_schema/2 keeps the valid fields, as atom keys" do
    raw_data = %{"nom_amenageur" => "Aménageur", "longitude" => Decimal.new("2.35"), "unknown_column" => "x"}

    assert DB.IRVEValidPDC.raw_data_to_schema(raw_data, DB.IRVEValidPDC.valid_fields()) ==
             %{nom_amenageur: "Aménageur", longitude: Decimal.new("2.35")}
  end
end
