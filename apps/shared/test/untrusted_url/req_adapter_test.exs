defmodule Transport.UntrustedURL.ReqAdapterTest do
  use ExUnit.Case, async: true
  alias Transport.UntrustedURL.ReqAdapter

  # Bypass fails the test on any request it does not expect: no expectation means "never reached".
  setup do
    {:ok, bypass: Bypass.open()}
  end

  test "connects to the checked address, with the URL's host name", %{bypass: bypass} do
    test_pid = self()

    Bypass.expect_once(bypass, "POST", "/siri", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:received, conn.host, body})
      Plug.Conn.resp(conn, 200, "ok")
    end)

    assert {:ok, %Req.Response{status: 200, body: "ok"}} =
             request(method: :post, url: "http://public.test:#{bypass.port}/siri", body: "<siri/>")

    assert_received {:received, "public.test", "<siri/>"}
  end

  test "falls back to the next checked address", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/", &Plug.Conn.resp(&1, 200, "ok"))

    assert {:ok, %Req.Response{status: 200}} = request(url: "http://dual.test:#{bypass.port}/")
  end

  test "refuses a URL without connecting", %{bypass: bypass} do
    assert {:error, %Transport.UntrustedURL.Error{reason: {:non_public_address, {127, 0, 0, 1}}}} =
             request(url: "http://127.0.0.1:#{bypass.port}/")
  end

  test "checks each redirect", %{bypass: bypass} do
    port = bypass.port
    Bypass.expect_once(bypass, "GET", "/start", &redirect(&1, "/next"))
    Bypass.expect_once(bypass, "GET", "/next", &redirect(&1, "http://127.0.0.1:#{port}/internal"))

    assert {:error, %Transport.UntrustedURL.Error{reason: {:non_public_address, {127, 0, 0, 1}}}} =
             request(url: "http://public.test:#{port}/start")

    for url <- [
          "http://public.test:#{port}/start",
          "http://public.test:#{port}/next",
          "http://127.0.0.1:#{port}/internal"
        ] do
      assert_received {:checked, ^url}
    end
  end

  test "refuses a redirect to another scheme", %{bypass: bypass} do
    Bypass.expect_once(bypass, "GET", "/start", &redirect(&1, "file:///etc/passwd"))

    assert {:error, %Transport.UntrustedURL.Error{reason: :unsupported_scheme}} =
             request(url: "http://public.test:#{bypass.port}/start")
  end

  test "receive_timeout bounds the whole exchange" do
    # The OS accepts the connection, nobody ever answers
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)

    assert {:error, %Req.TransportError{reason: :timeout}} =
             request(url: "http://public.test:#{port}/", receive_timeout: 50)
  end

  test "returns an error when Mint reports one for the request" do
    # Mint closes the connection after an HTTP/1.0 informational response with Transfer-Encoding
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(socket)

    spawn_link(fn ->
      {:ok, client} = :gen_tcp.accept(socket)
      {:ok, _request} = :gen_tcp.recv(client, 0)
      :ok = :gen_tcp.send(client, "HTTP/1.0 100 Continue\r\nTransfer-Encoding: chunked\r\n\r\n")
      Process.sleep(:infinity)
    end)

    assert {:error, %Req.TransportError{reason: :closed}} = request(url: "http://public.test:#{port}/")
  end

  test "does not support into:" do
    assert_raise ArgumentError, "into: is not supported", fn -> request(url: "http://public.test/", into: []) end
  end

  defp request(options),
    do: Req.request([adapter: fn request -> ReqAdapter.run(request, resolve: &resolve/1) end, retry: false] ++ options)

  # `.test` host names never resolve (RFC 6761): reaching the local server proves that the
  # adapter connects to the checked address, without resolving the host name again.
  defp resolve(url) do
    send(self(), {:checked, url})
    uri = URI.parse(url)

    case uri.host do
      "public.test" -> {:ok, uri, [{127, 0, 0, 1}]}
      # Bypass only listens on IPv4: connecting to ::1 fails
      "dual.test" -> {:ok, uri, [{0, 0, 0, 0, 0, 0, 0, 1}, {127, 0, 0, 1}]}
      _ -> Transport.UntrustedURL.resolve(url)
    end
  end

  defp redirect(conn, location), do: conn |> Plug.Conn.put_resp_header("location", location) |> Plug.Conn.resp(302, "")
end
