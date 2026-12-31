require "test_helper"

module Services
  module Api
    class AppCheckTest < ActiveSupport::TestCase
      setup do
        AppCheck.reset_key_cache!
        AppCheckTokenHelper.configure!
      end

      teardown do
        AppCheck.reset_key_cache!
      end

      test "a valid token verifies and names its app and client" do
        result = AppCheck.verify(AppCheckTokenHelper.token)
        assert result.success?
        assert_equal({app_id: AppCheckTokenHelper.app_id, client: "ios"}, result.data)
      end

      test "a token names the client its own app id is configured as" do
        android_id = "1:123456789012:android:fedcba"
        Rails.application.config.x.api.stubs(:app_check_apps).returns({AppCheckTokenHelper.app_id => "ios", android_id => "android"})

        assert_equal({app_id: android_id, client: "android"}, AppCheck.verify(AppCheckTokenHelper.token("sub" => android_id)).data)
        assert_equal "ios", AppCheck.verify(AppCheckTokenHelper.token).data[:client]
      end

      {
        wrong_issuer: {"iss" => "https://firebaseappcheck.googleapis.com/999"},
        wrong_audience: {"aud" => ["projects/999"]},
        wrong_app: {"sub" => "1:123456789012:ios:someone-else"},
        expired: {"exp" => 10.minutes.ago.to_i}
      }.each do |reason, overrides|
        test "refuses a token with #{reason}" do
          assert_equal [reason], AppCheck.verify(AppCheckTokenHelper.token(overrides)).errors
        end
      end

      test "refuses a token signed by another key" do
        assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token(signing_key: OpenSSL::PKey::RSA.new(2048))).errors
      end

      # Algorithm confusion: the public key is public, so a verifier that took the
      # algorithm from the token would accept anyone's HMAC made with it. Signed
      # by hand because the gem will not make such a token.
      test "refuses an HS256 token signed with the public key as its secret" do
        payload = AppCheckTokenHelper.token.split(".")[1]
        header = Base64.urlsafe_encode64({typ: "JWT", alg: "HS256", kid: AppCheckTokenHelper::DEFAULT_KID}.to_json, padding: false)
        signature = OpenSSL::HMAC.digest("SHA256", AppCheckTokenHelper.key.public_key.to_pem, "#{header}.#{payload}")
        forged = "#{header}.#{payload}.#{Base64.urlsafe_encode64(signature, padding: false)}"

        assert_equal [:malformed], AppCheck.verify(forged).errors
      end

      test "refuses alg none, a non-JWT typ, a non-string and an empty string as malformed" do
        [AppCheckTokenHelper.token(alg: "none"), AppCheckTokenHelper.token(typ: "at+jwt"), nil, "", "not.a.jwt", 12, "\xFF"].each do |bad|
          assert_equal [:malformed], AppCheck.verify(bad).errors, bad.inspect
        end
      end

      # The gem checks exp only when the claim is there.
      test "refuses a token that never expires" do
        assert_equal [:malformed], AppCheck.verify(token_without("exp")).errors
      end

      test "accepts a token issued a few seconds in the future" do
        assert AppCheck.verify(AppCheckTokenHelper.token("iat" => 30.seconds.from_now.to_i)).success?
      end

      test "with no apps configured every token is refused" do
        Rails.application.config.x.api.stubs(:app_check_apps).returns({})
        assert_equal [:not_configured], AppCheck.verify(AppCheckTokenHelper.token).errors
      end

      test "with no project number configured every token is refused" do
        Rails.application.config.x.api.stubs(:app_check_project_number).returns(nil)
        assert_equal [:not_configured], AppCheck.verify(AppCheckTokenHelper.token).errors
      end

      test "keys that cannot be fetched and are not cached are keys_unavailable" do
        AppCheckTokenHelper.stub_key_fetch_failure!
        assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors
      end

      test "a failed key fetch is not retried inside the cooldown" do
        AppCheckTokenHelper.expect_key_fetches(2)
        AppCheckTokenHelper.stub_key_fetch_failure!
        3.times { assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors }

        AppCheckTokenHelper.configure!
        travel AppCheck::UNKNOWN_KID_REFETCH_COOLDOWN + 1.second do
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end
      end

      test "an answer from Google that holds no usable keys is keys_unavailable" do
        [{status: 500, body: ""}, {status: 200, body: "<html>"}, {status: 200, body: "{}"}, {status: 200, body: %({"keys":[{"kid":"x"}]})}].each do |answer|
          AppCheck.reset_key_cache!
          WebMock.stub_request(:get, AppCheck::JWKS_URL).to_return(**answer)
          assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors, answer.inspect
        end
      end

      test "a cached key set survives a failed refetch" do
        AppCheckTokenHelper.expect_key_fetches(2)
        assert AppCheck.verify(AppCheckTokenHelper.token).success?
        AppCheckTokenHelper.stub_key_fetch_failure!
        assert AppCheck.verify(AppCheckTokenHelper.token).success?

        # An unknown kid past the cooldown is what makes the refetch happen.
        travel AppCheck::UNKNOWN_KID_REFETCH_COOLDOWN + 1.second do
          assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token(kid: "rotated")).errors
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end
      end

      test "a cached key set is refetched after KEY_TTL and not used past it" do
        AppCheckTokenHelper.expect_key_fetches(2)
        AppCheck.verify(AppCheckTokenHelper.token)

        travel AppCheck::KEY_REFRESH_AFTER - 1.minute do
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end

        AppCheckTokenHelper.stub_key_fetch_failure!
        travel AppCheck::KEY_TTL + 1.minute do
          assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors
        end
      end

      test "keys past five hours are refetched, and still used until six when that fails" do
        AppCheckTokenHelper.expect_key_fetches(3)
        assert AppCheck.verify(AppCheckTokenHelper.token).success?
        AppCheckTokenHelper.stub_key_fetch_failure!

        # Twice, inside the cooldown: only the first fetches.
        travel 5.hours + 1.minute do
          2.times { assert AppCheck.verify(AppCheckTokenHelper.token).success? }
        end
        travel 6.hours + 1.minute do
          assert_equal [:keys_unavailable], AppCheck.verify(AppCheckTokenHelper.token).errors
        end
      end

      test "a refetch past five hours replaces the keys" do
        AppCheckTokenHelper.expect_key_fetches(2)
        assert AppCheck.verify(AppCheckTokenHelper.token).success?
        rotated = OpenSSL::PKey::RSA.new(2048)

        travel 5.hours + 1.minute do
          AppCheckTokenHelper.stubs(:key).returns(rotated)
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end
        # The new keys count their own six hours, not the old ones'.
        travel 6.hours + 1.minute do
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end
      end

      test "unknown kids cause at most one key fetch inside the cooldown" do
        AppCheckTokenHelper.expect_key_fetches(1) # the first load; the junk kids arrive inside its cooldown
        AppCheck.verify(AppCheckTokenHelper.token)
        3.times { |i| assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token(kid: "junk-#{i}")).errors }
      end

      test "a rotated key is picked up once the cooldown has passed" do
        old_set = AppCheckTokenHelper.jwks_json.sub(AppCheckTokenHelper::DEFAULT_KID, "old-kid")
        WebMock.stub_request(:get, AppCheck::JWKS_URL).to_return({status: 200, body: old_set}, {status: 200, body: AppCheckTokenHelper.jwks_json})
        assert_equal [:bad_signature], AppCheck.verify(AppCheckTokenHelper.token).errors

        travel AppCheck::UNKNOWN_KID_REFETCH_COOLDOWN + 1.second do
          assert AppCheck.verify(AppCheckTokenHelper.token).success?
        end
      end

      test "with enforcement off any non-blank value passes as the ios client" do
        Rails.application.config.x.api.stubs(:app_check_enforced).returns(false)
        assert_equal "ios", AppCheck.verify("anything").data[:client]
        assert_equal [:malformed], AppCheck.verify("").errors
      end

      test "enforcement that is not set counts as on" do
        Rails.application.config.x.api.stubs(:app_check_enforced).returns(nil)
        assert_equal [:malformed], AppCheck.verify("anything").errors
      end

      private

      def token_without(claim)
        payload, header = JWT.decode(AppCheckTokenHelper.token, nil, false)
        JWT.encode(payload.except(claim), AppCheckTokenHelper.key, "RS256", header)
      end
    end
  end
end
