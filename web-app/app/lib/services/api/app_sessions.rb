# frozen_string_literal: true

module Services
  module Api
    # Signed-in installs of the mobile app. An app session is a row in
    # `sessions`, the table browser sessions use, so whatever ends a user's
    # sessions ends the app's too. The browser holds a signed row id; the app
    # holds an opaque token instead.
    #
    # As with Tokens, only the SHA-256 digest is stored. The secret exists in
    # `create`'s return value and nowhere else.
    class AppSessions
      PREFIX = "tga_"
      SECRET_LENGTH = 40
      SECRET_FORMAT = /\A#{PREFIX}[A-Za-z0-9]{#{SECRET_LENGTH}}\z/

      def self.create(user:, client:, ip:, user_agent:)
        secret = PREFIX + SecureRandom.alphanumeric(SECRET_LENGTH)
        session = ::Session.create!(
          user: user,
          client: client,
          ip_address: ip,
          user_agent: user_agent,
          last_active_at: Time.current,
          token_digest: digest(secret)
        )

        {session: session, secret: secret}
      end

      # The live session for a presented secret, or nil. Never raises.
      def self.authenticate(secret)
        session = find(secret)
        session unless session.nil? || session.expired?
      end

      # Slides the idle window forward at most once per RENEW_AFTER.
      # update_column: no validations, no callbacks, no updated_at churn.
      def self.record_use(session)
        return if session.last_active_at > ::Session::RENEW_AFTER.ago

        session.update_column(:last_active_at, Time.current)
      end

      # The session it ended, live or expired, or nil for a secret that names no
      # row: signing out twice is not an error.
      def self.revoke(secret) = find(secret)&.destroy

      # Whether this is meant to be an app token. Says nothing about whether it
      # is live. Compared as bytes: start_with? raises on some encodings.
      def self.shape?(token) = token.is_a?(String) && token.b.start_with?(PREFIX)

      # The row for a secret, expired or not. A malformed secret never reaches
      # the database. Matched as bytes: a regex raises on invalid UTF-8.
      def self.find(secret)
        return nil unless SECRET_FORMAT.match?(secret.to_s.b)

        candidate = digest(secret)
        session = ::Session.find_by(token_digest: candidate)
        session if session && ActiveSupport::SecurityUtils.secure_compare(session.token_digest, candidate)
      end

      def self.digest(secret) = Digest::SHA256.hexdigest(secret)

      private_class_method :find, :digest
    end
  end
end
