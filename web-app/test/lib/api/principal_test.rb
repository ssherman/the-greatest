require "test_helper"

module Api
  class PrincipalTest < ActiveSupport::TestCase
    def guest = Principal.new(user: nil, scopes: Principal::APP_GUEST_SCOPES, tier: :app_guest, install_id: "a" * 32)

    def app_reader(token: nil) = Principal.new(user: users(:regular_user), token: token, scopes: Principal::APP_READER_SCOPES, tier: :app)

    def personal = Principal.new(user: users(:regular_user), token: api_tokens(:regular_user_token), scopes: ["books:read"], tier: :member)

    def oauth = Principal.new(user: users(:regular_user), token: OauthAccessToken.new, scopes: ["books:read"], tier: :member)

    test "only the signed-out app install is a guest" do
      assert_equal [true, false, false, false], [guest, app_reader, personal, oauth].map(&:guest?)
    end

    test "both app tiers are the app and nothing else is" do
      assert_equal [true, true, false, false], [guest, app_reader, personal, oauth].map(&:app?)
    end

    test "token_kind names each kind of caller" do
      assert_equal %w[guest app personal oauth], [guest, app_reader, personal, oauth].map(&:token_kind)
    end

    test "an app reader's token_kind comes from the tier, whatever the token is" do
      assert_equal "app", app_reader(token: OauthAccessToken.new).token_kind
      assert_equal "app", app_reader(token: api_tokens(:regular_user_token)).token_kind
    end

    test "install_id is optional" do
      assert_equal "a" * 32, guest.install_id
      assert_nil personal.install_id
    end

    test "app scopes are fixed: a guest reads, a reader also has the library" do
      assert_equal %w[books:read], Principal::APP_GUEST_SCOPES
      assert_equal %w[books:read books:library:read books:library:write], Principal::APP_READER_SCOPES
      assert guest.scope?("books:read")
      refute guest.scope?("books:library:read")
      assert app_reader.scope?("books:library:write")
      refute app_reader.scope?("books:rankings:write")
    end
  end
end
