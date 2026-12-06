defmodule TransportWeb.ValidationView do
  use TransportWeb, :view
  import Phoenix.Controller, only: [current_url: 1]

  import TransportWeb.ResourceView, only: [gtfs_template: 1]

  import TransportWeb.NeTExValidationReportComponent,
    only: [netex_validation_report: 1, netex_validation_report_title: 1]

  import Phoenix.Component, only: [live_render: 3, link: 1]

  def render("_" <> _ = partial, assigns) do
    render(TransportWeb.ResourceView, partial, assigns)
  end

  def has_errors?([]), do: false
  def has_errors?(summary) when is_list(summary), do: true

  def warning_label("lon_lat_inverted"),
    do: dgettext("validations", "Longitude and latitude coordinates inverted")

  def warning_label("has_non_utf8_characters"),
    do: dgettext("validations", "Characters not encoded in UTF-8 (shown as �)")

  def warning_label("has_mojibake"),
    do: dgettext("validations", "Badly encoded characters (e.g. “Ã©” instead of “é”)")

  def warning_label(warning) when is_binary(warning), do: warning

  def encoding_label("UTF-8"), do: "UTF-8"
  def encoding_label("windows-1252"), do: "Windows-1252"
  def encoding_label("macintosh"), do: "Mac Roman"
  def encoding_label("unknown"), do: dgettext("validations", "Unknown")
  def encoding_label(encoding) when is_binary(encoding), do: encoding
end
