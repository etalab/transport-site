defmodule Transport.UntrustedURL.Error do
  @moduledoc "Returned as a Req error when `Transport.UntrustedURL.resolve/1` refuses a URL."
  defexception [:reason]

  # Generic on purpose: telling "not found" from "not allowed" would reveal internal host names
  @impl true
  def message(_), do: "URL refused (unsupported, unresolvable or non-public address)"
end

defmodule Transport.UntrustedURL.ReqAdapter do
  @moduledoc """
  Req adapter for untrusted URLs. Req calls it for each request and each redirect: it checks the
  URL with `Transport.UntrustedURL.resolve/1`, then connects to one of the checked addresses.

  An adapter because Req's `connect_options: [hostname: ...]` cannot pin each hop: it keeps
  the first host name across redirects, and starts a new Finch pool for each distinct value.

  `receive_timeout` bounds the whole exchange, connection included. `into:` is not supported.
  """

  # NOTE: no connection pool, on purpose. Each request (and each redirect) opens a new
  # connection to an address just checked, so a pooled connection can never be reused
  # for another host. Fine for low-volume untrusted URLs, not for high-frequency traffic.

  @doc "`:resolve` replaces `Transport.UntrustedURL.resolve/1` in tests."
  def run(request, opts \\ [])

  def run(%Req.Request{into: into}, _opts) when not is_nil(into), do: raise(ArgumentError, "into: is not supported")

  def run(%Req.Request{} = request, opts) do
    resolve = Keyword.get(opts, :resolve, &Transport.UntrustedURL.resolve/1)
    deadline = System.monotonic_time(:millisecond) + Req.Request.get_option(request, :receive_timeout, 15_000)

    with {:ok, uri, addresses} <- check(resolve, request.url),
         {:ok, conn} <- connect(uri, addresses, deadline),
         {:ok, response} <- send_request(conn, request, uri, deadline) do
      {request, response}
    else
      {:error, exception} -> {request, exception}
    end
  end

  defp check(resolve, url) do
    case resolve.(URI.to_string(url)) do
      {:ok, uri, addresses} -> {:ok, uri, addresses}
      {:error, reason} -> {:error, %Transport.UntrustedURL.Error{reason: reason}}
    end
  end

  # The host name only serves for the `Host` header, SNI and certificate checks: it is never resolved again
  defp connect(uri, addresses, deadline) do
    Enum.reduce_while(addresses, nil, fn address, _ ->
      options = [
        hostname: uri.host,
        mode: :passive,
        protocols: [:http1],
        transport_opts: [timeout: remaining(deadline)]
      ]

      case Mint.HTTP.connect(String.to_existing_atom(uri.scheme), address, uri.port, options) do
        {:ok, conn} -> {:halt, {:ok, conn}}
        {:error, error} -> {:cont, {:error, to_req_error(error)}}
      end
    end)
  end

  defp send_request(conn, request, uri, deadline) do
    method = request.method |> Atom.to_string() |> String.upcase()
    path = URI.to_string(%URI{path: uri.path || "/", query: uri.query})
    headers = for {name, values} <- request.headers, value <- values, do: {name, value}

    with {:ok, conn, ref} <- Mint.HTTP.request(conn, method, path, headers, request.body),
         {:ok, conn, acc} <- receive_response(conn, ref, deadline) do
      Mint.HTTP.close(conn)
      {:ok, Req.Response.new(status: acc.status, headers: acc.headers, body: IO.iodata_to_binary(acc.body))}
    else
      {:error, conn, error} ->
        Mint.HTTP.close(conn)
        {:error, to_req_error(error)}
    end
  end

  defp receive_response(conn, ref, deadline, acc \\ %{status: nil, headers: [], body: [], done: false, error: nil}) do
    case Mint.HTTP.recv(conn, 0, remaining(deadline)) do
      {:ok, conn, responses} ->
        case Enum.reduce(responses, acc, &collect(&1, ref, &2)) do
          %{error: %_{} = error} -> {:error, conn, error}
          %{done: true} = acc -> {:ok, conn, acc}
          acc -> receive_response(conn, ref, deadline, acc)
        end

      {:error, conn, error, _responses} ->
        {:error, conn, error}
    end
  end

  defp collect({:status, ref, status}, ref, acc), do: %{acc | status: status}
  defp collect({:headers, ref, headers}, ref, acc), do: %{acc | headers: acc.headers ++ headers}
  defp collect({:data, ref, data}, ref, acc), do: %{acc | body: [acc.body, data]}
  defp collect({:done, ref}, ref, acc), do: %{acc | done: true}
  defp collect({:error, ref, error}, ref, acc), do: %{acc | error: error}

  defp remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  # Same errors as Req's default (Finch) adapter
  defp to_req_error(%Mint.TransportError{reason: reason}), do: %Req.TransportError{reason: reason}
  defp to_req_error(%Mint.HTTPError{reason: reason}), do: %Req.HTTPError{protocol: :http1, reason: reason}
end
