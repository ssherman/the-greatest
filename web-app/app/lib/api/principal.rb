# frozen_string_literal: true

# Who is calling the API and what they may do. Built only by
# Services::Api::Authenticator; controllers read it and never look at a token.
# `token` is an ApiToken (a personal access token) or an OauthAccessToken (a
# connector's sign-in); both authenticate into this same struct and nothing
# downstream changes. `token_kind` says which, for audit lines.
#
# The mobile app adds two more callers, told apart by `tier` and never by the
# class of `token`: a signed-in reader (:app), and a signed-out install
# (:app_guest), which has no `user` and is known only by its `install_id`.
module Api
  Principal = Struct.new(:user, :token, :scopes, :tier, :install_id, keyword_init: true) do
    def scope?(required) = Api::Scopes.satisfies?(scopes, required)

    def guest? = tier == :app_guest

    def app? = tier == :app || guest?

    def token_kind
      return "guest" if guest?
      return "app" if app?

      token.is_a?(::OauthAccessToken) ? "oauth" : "personal"
    end
  end

  # What the app may do, whatever the account's membership or role: a phone
  # token is deliberately low-power. Assigned out here because a constant inside
  # the Struct.new block would land on Api, not on Principal.
  Principal::APP_READER_SCOPES = %w[books:read books:library:read books:library:write].freeze
  Principal::APP_GUEST_SCOPES = %w[books:read].freeze
end
