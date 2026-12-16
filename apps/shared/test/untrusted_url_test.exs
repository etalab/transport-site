defmodule Transport.UntrustedURLTest do
  use ExUnit.Case, async: true
  alias Transport.UntrustedURL

  # Each range: last address before, first and last inside, first address after.
  @ipv4_cases [
    {"0.0.0.0", false},
    {"0.255.255.255", false},
    {"1.0.0.0", true},
    {"9.255.255.255", true},
    {"10.0.0.0", false},
    {"10.255.255.255", false},
    {"11.0.0.0", true},
    {"100.63.255.255", true},
    {"100.64.0.0", false},
    {"100.127.255.255", false},
    {"100.128.0.0", true},
    {"126.255.255.255", true},
    {"127.0.0.0", false},
    {"127.255.255.255", false},
    {"128.0.0.0", true},
    {"169.253.255.255", true},
    {"169.254.0.0", false},
    {"169.254.169.254", false},
    {"169.254.255.255", false},
    {"169.255.0.0", true},
    {"172.15.255.255", true},
    {"172.16.0.0", false},
    {"172.31.255.255", false},
    {"172.32.0.0", true},
    {"191.255.255.255", true},
    {"192.0.0.0", false},
    {"192.0.0.255", false},
    {"192.0.1.0", true},
    {"192.0.1.255", true},
    {"192.0.2.0", false},
    {"192.0.2.255", false},
    {"192.0.3.0", true},
    {"192.88.98.255", true},
    {"192.88.99.0", false},
    {"192.88.99.255", false},
    {"192.88.100.0", true},
    {"192.167.255.255", true},
    {"192.168.0.0", false},
    {"192.168.255.255", false},
    {"192.169.0.0", true},
    {"198.17.255.255", true},
    {"198.18.0.0", false},
    {"198.19.255.255", false},
    {"198.20.0.0", true},
    {"198.51.99.255", true},
    {"198.51.100.0", false},
    {"198.51.100.255", false},
    {"198.51.101.0", true},
    {"203.0.112.255", true},
    {"203.0.113.0", false},
    {"203.0.113.255", false},
    {"203.0.114.0", true},
    {"223.255.255.255", true},
    {"224.0.0.0", false},
    {"239.255.255.255", false},
    {"240.0.0.0", false},
    {"255.255.255.255", false},
    {"1.1.1.1", true},
    {"8.8.8.8", true}
  ]

  @ipv6_cases [
    {"::", false},
    {"::1", false},
    {"::ffff:127.0.0.1", false},
    {"::ffff:8.8.8.8", false},
    {"64:ff9b::7f00:1", false},
    {"64:ff9b::808:808", false},
    {"100::1", false},
    {"fc00::1", false},
    {"fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"fe80::1", false},
    {"febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"ff02::1", false},
    {"1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"2000::", true},
    {"2001::", false},
    {"2001:0:4136:e378:8000:63bf:3fff:fdd2", false},
    {"2001:1ff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"2001:200::", true},
    {"2001:db7:ffff:ffff:ffff:ffff:ffff:ffff", true},
    {"2001:db8::", false},
    {"2001:db8:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"2001:db9::", true},
    {"2001:ffff:ffff:ffff:ffff:ffff:ffff:ffff", true},
    {"2002::", false},
    {"2002:7f00:1::", false},
    {"2002:ffff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"2003::", true},
    {"3ffe:ffff:ffff:ffff:ffff:ffff:ffff:ffff", true},
    {"3fff::", false},
    {"3fff:fff:ffff:ffff:ffff:ffff:ffff:ffff", false},
    {"3fff:1000::", true},
    {"3fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", true},
    {"4000::", false},
    {"2606:4700:4700::1111", true},
    {"2a00:1450:4007:80e::200e", true}
  ]

  describe "public_address?/1" do
    for {address, public?} <- @ipv4_cases ++ @ipv6_cases do
      test "#{address} is #{if public?, do: "public", else: "not public"}" do
        assert UntrustedURL.public_address?(ip(unquote(address))) == unquote(public?)
      end
    end
  end

  describe "resolve/2 with a stubbed resolver" do
    test "returns the parsed URL and every resolved address" do
      resolver = resolver(%{"example.com" => ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"]})

      assert {:ok, %URI{scheme: "https", host: "example.com", port: 443, path: "/gbfs.json"}, addresses} =
               UntrustedURL.resolve("https://example.com/gbfs.json", resolver: resolver)

      assert addresses == [ip("93.184.216.34"), ip("2606:2800:220:1:248:1893:25c8:1946")]
    end

    test "accepts a host without IPv6 address" do
      resolver = resolver(%{"example.com" => ["93.184.216.34"]})

      assert {:ok, _uri, [{93, 184, 216, 34}]} = UntrustedURL.resolve("http://example.com", resolver: resolver)
    end

    test "refuses a host when one address out of several is internal" do
      resolver = resolver(%{"mixed.example.com" => ["93.184.216.34", "127.0.0.1"]})

      assert {:error, {:non_public_address, {127, 0, 0, 1}}} ==
               UntrustedURL.resolve("http://mixed.example.com/", resolver: resolver)
    end

    test "refuses a host with a public IPv4 address and an internal IPv6 address" do
      resolver = resolver(%{"mixed.example.com" => ["93.184.216.34", "fd00::1"]})

      assert {:error, {:non_public_address, ip("fd00::1")}} ==
               UntrustedURL.resolve("http://mixed.example.com/", resolver: resolver)
    end

    test "reports the resolver error when no address is found" do
      resolver = fn _host, _family -> {:error, :timeout} end

      assert {:error, {:resolution_failed, :timeout}} ==
               UntrustedURL.resolve("http://slow.example.com/", resolver: resolver)
    end

    test "resolves the host of the URL, not the userinfo nor the fragment" do
      test_pid = self()

      resolver = fn host, family ->
        send(test_pid, {:resolved, host})
        resolver(%{"example.com" => ["93.184.216.34"]}).(host, family)
      end

      assert {:ok, %URI{host: "example.com"}, _} =
               UntrustedURL.resolve("http://127.0.0.1:80@example.com/", resolver: resolver)

      assert {:ok, %URI{host: "example.com"}, _} =
               UntrustedURL.resolve("http://example.com#@127.0.0.1", resolver: resolver)

      refute_received {:resolved, ~c"127.0.0.1"}
    end
  end

  test "resolve/2 refuses invalid UTF-8 (e.g. a latin-1 `Location` header)" do
    assert {:error, :invalid_url} == UntrustedURL.resolve("http://example.com/" <> <<0xE9>> <> ".csv")
    assert {:error, :invalid_url} == UntrustedURL.resolve("http://ex" <> <<0xE9>> <> "mple.com/")
  end

  describe "resolve/2 refuses before any lookup" do
    for {url, reason} <- [
          {"file:///etc/passwd", :unsupported_scheme},
          {"gopher://example.com:70/_", :unsupported_scheme},
          {"ftp://example.com/file.zip", :unsupported_scheme},
          {"javascript:alert(1)", :unsupported_scheme},
          {"example.com/gbfs.json", :unsupported_scheme},
          {"//example.com/gbfs.json", :unsupported_scheme},
          {"http://", :missing_host},
          {"http:///etc/passwd", :missing_host},
          {"http://exa mple.com", :invalid_url},
          {"http://example.com:0/", :invalid_url},
          {"http://example.com:65536/", :invalid_url}
        ] do
      test "#{url}" do
        test_pid = self()

        resolver = fn host, _family ->
          send(test_pid, {:resolved, host})
          {:error, :nxdomain}
        end

        assert {:error, unquote(reason)} == UntrustedURL.resolve(unquote(url), resolver: resolver)
        refute_received {:resolved, _}
      end
    end
  end

  describe "resolve/2 with the system resolver (no network: literals and hosts file)" do
    for url <- [
          "http://127.0.0.1:4000/",
          "http://127.1/",
          "http://2130706433/",
          "http://0177.0.0.1/",
          "http://0/",
          "http://0.0.0.0/",
          "http://[::1]/",
          "http://[::]/",
          "http://[::ffff:127.0.0.1]/",
          "http://[::ffff:7f00:1]/",
          "http://localhost/",
          "http://LOCALHOST./"
        ] do
      test "refuses #{url}" do
        assert {:error, {:non_public_address, _}} = UntrustedURL.resolve(unquote(url))
      end
    end

    # Hex literals are read as 127.0.0.1 by the macOS resolver, as an unknown name on Linux: refused either way.
    test "refuses http://0x7f000001/" do
      assert {:error, reason} = UntrustedURL.resolve("http://0x7f000001/")
      assert match?({:non_public_address, _}, reason) or reason == {:resolution_failed, :nxdomain}
    end

    test "accepts a public IP literal" do
      assert {:ok, %URI{host: "1.1.1.1"}, [{1, 1, 1, 1}]} = UntrustedURL.resolve("https://1.1.1.1/")
    end
  end

  defp ip(address) do
    {:ok, ip} = address |> String.to_charlist() |> :inet.parse_address()
    ip
  end

  # Mimics `:inet.getaddrs/2`: one lookup per address family, `:nxdomain` when there is no address.
  defp resolver(hosts) do
    fn host, family ->
      size = if family == :inet, do: 4, else: 8

      case hosts |> Map.get(to_string(host), []) |> Enum.map(&ip/1) |> Enum.filter(&(tuple_size(&1) == size)) do
        [] -> {:error, :nxdomain}
        addresses -> {:ok, addresses}
      end
    end
  end
end
