require "test_helper"

module Services
  class AuthProviderHintTest < ActiveSupport::TestCase
    test "a social account answers its provider and the registry's label" do
      assert_equal({provider: "google", label: AuthProviderRegistry.all.fetch("google").fetch("label")},
        AuthProviderHint.call(users(:google_user).email))
    end

    test "a provider whose button is turned off is still named" do
      registry = AuthProviderRegistry.all.deep_dup
      registry["google"]["enabled"] = false
      AuthProviderRegistry.stubs(:all).returns(registry)

      assert_equal "google", AuthProviderHint.call(users(:google_user).email)[:provider]
    end

    test "X is named by its label, not by its provider name" do
      users(:google_user).update_columns(external_provider: User.external_providers.fetch("twitter"))

      assert_equal({provider: "twitter", label: "X"}, AuthProviderHint.call(users(:google_user).email))
    end

    test "a password account, an account with no provider and an unknown address all answer nil" do
      [users(:password_user).email, users(:regular_user).email, "no-such-account@example.com"].each do |email|
        assert_nil AuthProviderHint.call(email), email
      end
    end

    test "case is ignored" do
      assert_equal "google", AuthProviderHint.call(users(:google_user).email.upcase)[:provider]
    end

    test "a blank address is nil without a lookup" do
      assert_no_queries do
        [nil, "", "  "].each { |blank| assert_nil AuthProviderHint.call(blank) }
      end
    end
  end
end
