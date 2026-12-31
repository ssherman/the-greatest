require "jwt"
require "openssl"

# Builds real, really-signed Firebase App Check tokens so tests exercise the
# actual verifier instead of a stub. Modelled on FirebaseTokenHelper: one RSA
# key per process, memoised because keygen is slow, and Google's key endpoint
# stubbed with WebMock so the service's own HTTP and key parsing run.
#
# Everything here is undone when the test ends: the config values are Mocha
# stubs and the key fetch is a WebMock stub. The one thing that outlives a test
# is the service's key cache, so call Services::Api::AppCheck.reset_key_cache!
# in setup and teardown.
module AppCheckTokenHelper
  DEFAULT_KID = "app-check-test-kid".freeze
  PROJECT_NUMBER = "123456789012".freeze
  APP_ID = "1:123456789012:ios:abcdef".freeze

  class << self
    def project_number = PROJECT_NUMBER

    def app_id = APP_ID

    def key
      @key ||= OpenSSL::PKey::RSA.new(2048)
    end

    def jwks_json
      jwk = JWT::JWK.new(key.public_key, {kid: DEFAULT_KID, use: "sig", alg: "RS256"})
      {keys: [jwk.export]}.to_json
    end

    # Registers the test app and serves jwks_json from Google's key endpoint.
    def configure!
      config = Rails.application.config.x.api
      config.stubs(:app_check_project_number).returns(project_number)
      config.stubs(:app_check_apps).returns({app_id => "ios"})
      stub_key_fetch { {status: 200, body: jwks_json, headers: {"Content-Type" => "application/json"}} }
    end

    # Every key fetch from here on fails to connect.
    def stub_key_fetch_failure!
      stub_key_fetch { raise Errno::ECONNREFUSED }
    end

    # Exactly n key fetches, failed ones included, during the test. Mocha checks
    # the count when the test ends.
    def expect_key_fetches(n)
      expects(:key_fetched).times(n)
    end

    # A valid App Check token. Pass claims to break exactly one at a time, or
    # kid:, alg:, typ: or signing_key: to break the header or the signature.
    # **claims is what lets a caller write token("exp" => 1) without braces:
    # Ruby reads that as keywords in a method that takes any.
    def token(overrides = {}, kid: DEFAULT_KID, alg: "RS256", typ: "JWT", signing_key: key, **claims)
      now = Time.now.to_i
      payload = {
        "iss" => "https://firebaseappcheck.googleapis.com/#{project_number}",
        "aud" => ["projects/#{project_number}", "projects/the-greatest-books"],
        "sub" => app_id,
        "iat" => now,
        "exp" => now + 3600
      }.merge(overrides, claims)

      JWT.encode(payload, (alg == "none") ? nil : signing_key, alg, {"typ" => typ, "kid" => kid})
    end

    def header(overrides = {})
      {"X-Firebase-AppCheck" => token(overrides)}
    end

    # What a signed-out install sends, each call a new install. ip: makes the
    # request come from that address.
    def guest_headers(ip: nil)
      headers = header.merge("Authorization" => "Bearer #{Services::Api::GuestPasses.issue[:token]}")
      ip ? headers.merge("REMOTE_ADDR" => ip) : headers
    end

    # What a signed-in install sends, each call a new app session for `user`.
    def reader_headers(user)
      made = Services::Api::AppSessions.create(user: user, client: "ios", ip: "203.0.113.1", user_agent: "app test")
      header.merge("Authorization" => "Bearer #{made[:secret]}")
    end

    private

    # A method, not a constant: see FirebaseTokenHelper.certs_url.
    def jwks_url = Services::Api::AppCheck::JWKS_URL

    def stub_key_fetch
      WebMock.stub_request(:get, jwks_url).to_return do
        key_fetched
        yield
      end
    end

    # What expect_key_fetches counts.
    def key_fetched
    end
  end
end
