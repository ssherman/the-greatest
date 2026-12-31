require "test_helper"

module Services
  module Api
    class GuestPassesTest < ActiveSupport::TestCase
      test "an issued pass verifies to its install id" do
        pass = GuestPasses.issue
        assert pass[:token].start_with?("tgg_")
        assert_match(/\A[0-9a-f]{32}\z/, pass[:install_id])
        assert_equal pass[:install_id], GuestPasses.verify(pass[:token])
        assert_in_delta 90.days.from_now, pass[:expires_at], 5
      end

      test "two passes have different install ids" do
        assert_not_equal GuestPasses.issue[:install_id], GuestPasses.issue[:install_id]
      end

      test "an expired pass does not verify" do
        pass = GuestPasses.issue(now: 91.days.ago)
        assert_nil GuestPasses.verify(pass[:token])
      end

      test "a pass verifies until exactly the expiry it was issued with, by the caller's clock" do
        pass = GuestPasses.issue(now: Time.zone.local(2026, 1, 1, 12, 0, 0.75))

        assert_equal pass[:install_id], GuestPasses.verify(pass[:token], now: pass[:expires_at] - 0.001)
        assert_nil GuestPasses.verify(pass[:token], now: pass[:expires_at])
      end

      test "a tampered pass, a foreign token and junk do not verify" do
        token = GuestPasses.issue[:token]
        [token.sub(/.\z/) { |c| (c == "a") ? "b" : "a" }, "tgg_", "tg_#{"m" * 40}", nil, "", "tgg_not-signed"].each do |bad|
          assert_nil GuestPasses.verify(bad), bad.inspect
        end
      end

      test "a pass whose contents were swapped under another pass's signature does not verify" do
        contents, signature = [GuestPasses.issue, GuestPasses.issue].map { |pass| pass[:token] }
        signature_length = OpenSSL::Digest.new("SHA256").digest_length * 2

        assert_nil GuestPasses.verify(contents[0...-signature_length] + signature[-signature_length..])
      end

      test "a message the app signed for another purpose does not verify" do
        payload = {"i" => SecureRandom.hex(16), "e" => 1.day.from_now.to_i}
        sign = ->(purpose) do
          key = Rails.application.key_generator.generate_key(purpose)
          ActiveSupport::MessageVerifier.new(key, digest: "SHA256", serializer: :json, url_safe: true).generate(payload)
        end

        assert_equal payload["i"], GuestPasses.verify("tgg_#{sign.call(GuestPasses::PURPOSE)}")
        assert_nil GuestPasses.verify("tgg_#{sign.call("something.else")}")
      end

      test "verify and shape? answer for any input without raising" do
        [12, :tgg_symbol, ["tgg_"], {}, Object.new, "\xFF", "tgg_".encode("UTF-16LE")].each do |bad|
          assert_nil GuestPasses.verify(bad), bad.inspect
          assert_equal false, GuestPasses.shape?(bad), bad.inspect
        end
        assert_nil GuestPasses.verify("tgg_\xFF--#{"a" * 64}")
        assert_nil GuestPasses.verify("tgg_\u00e9\u0000--#{"a" * 64}")
      end

      test "shape? recognises only the guest prefix, without checking the signature" do
        assert_equal true, GuestPasses.shape?(GuestPasses.issue[:token])
        assert_equal true, GuestPasses.shape?("tgg_not-signed")
        assert_equal false, GuestPasses.shape?("tg_#{"m" * 40}")
        assert_equal false, GuestPasses.shape?(nil)
      end

      test "a pass contains no whitespace, so it survives an Authorization header" do
        assert_no_match(/\s/, GuestPasses.issue[:token])
      end

      test "a pass is URL-safe, so logs and proxies never have to escape it" do
        assert_match(/\A[A-Za-z0-9_-]+\z/, GuestPasses.issue[:token])
      end
    end
  end
end
