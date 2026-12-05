require "test_helper"

module Services
  module Books
    module Covers
      class SafeDownloadTest < ActiveSupport::TestCase
        PUBLIC_IP = "93.184.216.34"

        def resolve(host, *ips)
          Addrinfo.stubs(:getaddrinfo).with(host, anything, nil, :STREAM).returns(ips.map { |ip| Addrinfo.tcp(ip, 443) })
        end

        def assert_blocked(url)
          error = assert_raises(SafeDownload::Error) { SafeDownload.call(url) }
          assert_equal "blocked_address", error.reason
        end

        test "downloads a public image into a tempfile" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/a/cover.jpg").to_return(status: 200, body: "abc")

          file = SafeDownload.call("https://example.com/a/cover.jpg")

          assert_equal "abc", file.read
          assert_equal "cover.jpg", file.original_filename
        ensure
          file&.close!
        end

        test "connects to the validated address" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/c.jpg").to_return(status: 200, body: "x")
          Net::HTTP.any_instance.expects(:ipaddr=).with(PUBLIC_IP)

          SafeDownload.call("https://example.com/c.jpg").close!
        end

        {
          "127.0.0.1" => "loopback", "10.0.0.5" => "private", "169.254.169.254" => "link-local",
          "::1" => "v6 loopback", "::ffff:127.0.0.1" => "mapped", "100.64.0.1" => "cgnat",
          "64:ff9b::7f00:1" => "nat64", "fd00::1" => "ula", "0.0.0.0" => "unspecified"
        }.each do |ip, label|
          test "refuses a host resolving to #{label} (#{ip}) without connecting" do
            resolve("evil.example", ip)
            Net::HTTP.any_instance.expects(:start).never

            assert_blocked "https://evil.example/c.jpg"
          end
        end

        test "refuses when any one of several addresses is non-public" do
          resolve("mixed.example", PUBLIC_IP, "10.0.0.5")
          Net::HTTP.any_instance.expects(:start).never

          assert_blocked "https://mixed.example/c.jpg"
        end

        test "refuses a decimal host that resolves to loopback" do
          resolve("2130706433", "127.0.0.1")
          Net::HTTP.any_instance.expects(:start).never

          assert_blocked "http://2130706433/c.jpg"
        end

        test "refuses a host that resolves to nothing" do
          Addrinfo.stubs(:getaddrinfo).raises(SocketError, "no such host")

          assert_blocked "https://nowhere.example/c.jpg"
        end

        test "refuses userinfo, odd ports and other schemes" do
          Net::HTTP.any_instance.expects(:start).never

          assert_blocked "https://user:pass@example.com/c.jpg"
          assert_blocked "https://example.com:6379/c.jpg"
          assert_blocked "ftp://example.com/c.jpg"
        end

        test "refuses a redirect to a non-public address before connecting to it" do
          resolve("example.com", PUBLIC_IP)
          resolve("metadata.example", "169.254.169.254")
          stub_request(:get, "https://example.com/c.jpg").to_return(status: 302, headers: {"Location" => "http://metadata.example/latest"})
          stub = stub_request(:get, "http://metadata.example/latest")

          assert_blocked "https://example.com/c.jpg"
          assert_not_requested stub
        end

        test "follows a relative redirect" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/c.jpg").to_return(status: 301, headers: {"Location" => "/real.jpg"})
          stub_request(:get, "https://example.com/real.jpg").to_return(status: 200, body: "ok")

          file = SafeDownload.call("https://example.com/c.jpg")

          assert_equal "ok", file.read
        ensure
          file&.close!
        end

        test "gives up after three redirects" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, /example\.com/).to_return(status: 302, headers: {"Location" => "/next"})

          error = assert_raises(SafeDownload::Error) { SafeDownload.call("https://example.com/c.jpg") }

          assert_equal "download_failed", error.reason
          assert_requested :get, /example\.com/, times: 4
        end

        test "a body over the cap is too_large" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/big.jpg").to_return(status: 200, body: "a" * (Rules::MAX_BYTES + 1))

          error = assert_raises(SafeDownload::Error) { SafeDownload.call("https://example.com/big.jpg") }

          assert_equal "too_large", error.reason
        end

        test "a timeout is download_failed" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/c.jpg").to_timeout

          error = assert_raises(SafeDownload::Error) { SafeDownload.call("https://example.com/c.jpg") }

          assert_equal "download_failed", error.reason
        end

        test "a non-2xx final status is download_failed" do
          resolve("example.com", PUBLIC_IP)
          stub_request(:get, "https://example.com/c.jpg").to_return(status: 404)

          error = assert_raises(SafeDownload::Error) { SafeDownload.call("https://example.com/c.jpg") }

          assert_equal "download_failed", error.reason
        end
      end
    end
  end
end
