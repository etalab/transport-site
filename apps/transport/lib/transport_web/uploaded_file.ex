defmodule TransportWeb.UploadedFile do
  @moduledoc """
  A file uploaded through a LiveView, then submitted by a regular form.

  The form only carries the file UUID: the path is always built here, on the server.
  """
  # Nothing else can become part of a path
  @uuid_format ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  @doc "Copies a file into the uploads directory, then returns the UUID naming the copy."
  @spec store!(Path.t()) :: binary()
  def store!(source_path) do
    uuid = Ecto.UUID.generate()
    File.mkdir_p!(directory())
    File.cp!(source_path, Path.join(directory(), uuid))
    uuid
  end

  @doc """
  Returns the server path of a file copied by `store!/1`, from the UUID that `store!/1` returned.

  The UUID comes back from a form, so it is untrusted: anything but the UUID of a copied file
  gives `:error`. This is the only guarantee: who uploaded the file and what it contains are not checked.

  iex> uuid = store!("mix.exs") # copies mix.exs, returns the UUID naming the copy
  iex> fetch_path(uuid) == {:ok, Path.join(directory(), uuid)}
  true
  iex> fetch_path(Ecto.UUID.generate())
  :error
  iex> fetch_path("/etc/hosts")
  :error
  iex> fetch_path("../../etc/passwd")
  :error
  iex> fetch_path(uuid <> "/../../../etc/hosts")
  :error
  iex> fetch_path(String.upcase(uuid))
  :error
  iex> fetch_path(uuid <> "\\n")
  :error
  iex> fetch_path(%{"0" => uuid})
  :error
  """
  @spec fetch_path(term()) :: {:ok, Path.t()} | :error
  def fetch_path(uuid) when is_binary(uuid) do
    path = Path.join(directory(), uuid)
    if Regex.match?(@uuid_format, uuid) and File.regular?(path), do: {:ok, path}, else: :error
  end

  def fetch_path(_uuid), do: :error

  def directory, do: Path.join(System.tmp_dir!(), "uploaded_files")
end
