# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "socket"

module Services
  module Books
    module Covers
      # The one downloader for every cover URL, whoever supplied it (an admin, an
      # agent, a provider page). It only talks to public internet addresses: the
      # host is resolved here, every address must be public, and the connection
      # goes to the validated address itself so a second lookup cannot answer
      # differently. Redirects are followed by hand (at most 3) and each hop is
      # checked the same way. Callers see fixed reasons only; the detail is logged
      # without the URL's path or query.
      class SafeDownload
        class Error < StandardError
          attr_reader :reason

          def initialize(reason)
            @reason = reason
            super(reason)
          end
        end

        MAX_REDIRECTS = 3
        OPEN_TIMEOUT = 5
        READ_TIMEOUT = 10
        DEADLINE = 30
        PORTS = {"http" => 80, "https" => 443}.freeze

        BLOCKED_RANGES = %w[
          0.0.0.0/8 100.64.0.0/10 192.0.0.0/24 198.18.0.0/15 224.0.0.0/4 240.0.0.0/4
          ::/128 ff00::/8 fc00::/7 fe80::/10
        ].map { |cidr| IPAddr.new(cidr) }.freeze
        NAT64 = IPAddr.new("64:ff9b::/96")

        # A Tempfile (binmode, rewound) that answers original_filename, or raises Error.
        def self.call(url)
          new(url).call
        end

        def initialize(url)
          @url = url
          @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
        end

        def call
          current = @url.to_s
          (MAX_REDIRECTS + 1).times do
            uri, address = validate(current)
            result = fetch(uri, address)
            return result if result.is_a?(Tempfile)

            current = URI.join(uri.to_s, result).to_s
          end
          fail_with("download_failed", "too many redirects", host_of(current))
        rescue Error
          raise
        rescue => e
          fail_with("download_failed", e.class.name, host_of(current))
        end

        private

        def validate(raw)
          uri = URI.parse(raw)
          fail_with("blocked_address", "scheme or host", host_of(raw)) unless PORTS.key?(uri.scheme) && uri.host.present?
          fail_with("blocked_address", "userinfo", uri.host) if uri.userinfo.present?
          fail_with("blocked_address", "port #{uri.port}", uri.host) unless uri.port == PORTS.fetch(uri.scheme)

          addresses = Addrinfo.getaddrinfo(uri.host.delete_prefix("[").delete_suffix("]"), uri.port, nil, :STREAM).map(&:ip_address)
          fail_with("blocked_address", "no address", uri.host) if addresses.empty?
          addresses.each { |a| fail_with("blocked_address", "non-public address", uri.host) unless public_address?(a) }
          [uri, addresses.first]
        rescue URI::Error, SocketError => e
          fail_with("blocked_address", e.class.name, host_of(raw))
        end

        def public_address?(text)
          ip = IPAddr.new(text.to_s.sub(/%.*\z/, ""))
          ip = ip.native if ip.ipv4_mapped?
          ip = IPAddr.new(ip.to_i & 0xFFFFFFFF, Socket::AF_INET) if ip.ipv6? && NAT64.include?(ip)
          return false if ip.loopback? || ip.private? || ip.link_local?

          BLOCKED_RANGES.none? { |range| range.family == ip.family && range.include?(ip) }
        rescue IPAddr::Error
          false
        end

        # A Tempfile on success, the Location string on a redirect.
        def fetch(uri, address)
          http = Net::HTTP.new(uri.host, uri.port)
          http.ipaddr = address
          http.use_ssl = uri.scheme == "https"
          http.open_timeout = OPEN_TIMEOUT
          http.read_timeout = READ_TIMEOUT
          http.start do
            http.request(Net::HTTP::Get.new(uri.request_uri, "User-Agent" => "TheGreatestBooks cover fetch")) do |response|
              case response
              when Net::HTTPSuccess then return stream(response, uri)
              when Net::HTTPRedirection
                location = response["location"]
                fail_with("download_failed", "redirect without location", uri.host) if location.blank?
                return location
              else
                fail_with("download_failed", "HTTP #{response.code}", uri.host)
              end
            end
          end
        end

        def stream(response, uri)
          fail_with("too_large", "declared length", uri.host) if response["content-length"].to_i > Rules::MAX_BYTES

          file = Tempfile.new("cover", binmode: true)
          done = false
          begin
            size = 0
            response.read_body do |chunk|
              size += chunk.bytesize
              fail_with("too_large", "body", uri.host) if size > Rules::MAX_BYTES
              fail_with("download_failed", "deadline", uri.host) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > @deadline
              file.write(chunk)
            end
            done = true
          ensure
            file.close! unless done
          end
          file.rewind
          name = File.basename(uri.path.to_s)
          file.define_singleton_method(:original_filename) { name }
          file
        end

        def fail_with(reason, detail, host = nil)
          Rails.logger.warn("event=cover_download_refused reason=#{reason} host=#{host} detail=#{detail}")
          raise Error, reason
        end

        def host_of(raw)
          URI.parse(raw.to_s).host
        rescue
          nil
        end
      end
    end
  end
end
