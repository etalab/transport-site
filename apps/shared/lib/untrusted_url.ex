defmodule Transport.UntrustedURL do
  @moduledoc """
  Checks an untrusted URL (user input, resource URL, redirect target…) before any request.

  Requires http(s) and resolves the host. Returns `{:ok, uri, addresses}` (all the host's IPv4
  and IPv6 addresses) if all of them are public, `{:error, reason}` otherwise (see `t:reason/0`).
  Connecting to these addresses, rather than resolving the host again, prevents DNS rebinding.
  Each redirect target is a new URL to check.
  """

  @type reason ::
          :invalid_url
          | :unsupported_scheme
          | :missing_host
          | {:resolution_failed, term()}
          | {:non_public_address, :inet.ip_address()}

  # https://www.iana.org/assignments/iana-ipv4-special-registry/
  @ipv4_non_public ~w(
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24
    192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
  )

  # Allow-list: IANA only assigns unicast from 2000::/3
  # https://www.iana.org/assignments/ipv6-address-space/
  @ipv6_global_unicast "2000::/3"

  # https://www.iana.org/assignments/iana-ipv6-special-registry/
  @ipv6_non_public ~w(2001::/23 2001:db8::/32 2002::/16 3fff::/20)

  @doc "`:resolver` replaces `:inet.getaddrs/2` in tests."
  @spec resolve(String.t(), keyword()) :: {:ok, URI.t(), [:inet.ip_address(), ...]} | {:error, reason()}
  def resolve(url, opts \\ []) when is_binary(url) do
    resolver = Keyword.get(opts, :resolver, &:inet.getaddrs/2)

    with {:ok, uri} <- parse(url),
         {:ok, addresses} <- lookup(uri.host, resolver),
         :ok <- all_public(addresses) do
      {:ok, uri, addresses}
    end
  end

  @doc "`Req.request/1` through `Transport.UntrustedURL.ReqAdapter`, which checks each request and redirect."
  def request(options),
    do: Transport.Req.impl().request(Keyword.put(options, :adapter, &Transport.UntrustedURL.ReqAdapter.run/1))

  @spec public_address?(:inet.ip_address()) :: boolean()
  def public_address?({_, _, _, _} = ip), do: not Enum.any?(@ipv4_non_public, &in_range?(ip, &1))

  def public_address?({_, _, _, _, _, _, _, _} = ip) do
    in_range?(ip, @ipv6_global_unicast) and not Enum.any?(@ipv6_non_public, &in_range?(ip, &1))
  end

  defp parse(url) do
    # NOTE: `URI.new/1` raises on invalid UTF-8
    case if(String.valid?(url), do: URI.new(url), else: {:error, url}) do
      {:ok, %URI{scheme: scheme}} when scheme not in ["http", "https"] -> {:error, :unsupported_scheme}
      {:ok, %URI{host: host}} when host in [nil, ""] -> {:error, :missing_host}
      {:ok, %URI{port: port}} when port not in 1..65_535 -> {:error, :invalid_url}
      {:ok, uri} -> {:ok, uri}
      {:error, _} -> {:error, :invalid_url}
    end
  end

  defp lookup(host, resolver) do
    host = String.to_charlist(host)

    case Enum.map([:inet, :inet6], &resolver.(host, &1)) do
      [{:error, reason}, {:error, _}] -> {:error, {:resolution_failed, reason}}
      results -> {:ok, for({:ok, addresses} <- results, address <- addresses, do: address)}
    end
  end

  defp all_public(addresses) do
    case Enum.find(addresses, &(not public_address?(&1))) do
      nil -> :ok
      address -> {:error, {:non_public_address, address}}
    end
  end

  defp in_range?(ip, cidr) do
    [network, size] = String.split(cidr, "/")
    {:ok, network} = network |> String.to_charlist() |> :inet.parse_address()
    size = String.to_integer(size)
    prefix(ip, size) == prefix(network, size)
  end

  defp prefix(ip, size) do
    <<prefix::bitstring-size(^size), _::bitstring>> = to_bits(ip)
    prefix
  end

  defp to_bits({_, _, _, _} = ip), do: for(part <- Tuple.to_list(ip), into: <<>>, do: <<part::8>>)
  defp to_bits(ip), do: for(part <- Tuple.to_list(ip), into: <<>>, do: <<part::16>>)
end
