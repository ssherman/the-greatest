# frozen_string_literal: true

module Services
  module Api
    # Guest passes: how a signed-out install of the mobile app identifies itself.
    # A pass carries a random install id, so rate limits can count one install
    # rather than everyone behind the same network address. It says nothing about
    # the person or the phone.
    #
    # Rails signs a pass and never stores it, so issuing one costs no database
    # write, and one pass cannot be revoked. A pass alone is not proof that the
    # request comes from our app: that is AppCheck's job.
    class GuestPasses
      PREFIX = "tgg_"
      LIFETIME = 90.days

      # Names the signing key, so nothing else the app signs passes as a guest
      # pass. Changing it invalidates every pass already handed out.
      PURPOSE = "api.app.guest_pass.v1"

      # Whole seconds, because that is what the pass carries: the expiry the app
      # is told is exactly the one verify applies.
      def self.issue(now: Time.current)
        install_id = SecureRandom.hex(16)
        expires_at = (now + LIFETIME).change(usec: 0)
        message = verifier.generate({"i" => install_id, "e" => expires_at.to_i})

        {token: PREFIX + message, install_id: install_id, expires_at: expires_at}
      end

      # The install id of a live pass, or nil for anything else. Never raises.
      # The expiry is in the signed payload and not the verifier's own
      # expires_at, which only ever reads the system clock and would ignore now.
      def self.verify(token, now: Time.current)
        return nil unless shape?(token)

        payload = verifier.verify(token.b.delete_prefix(PREFIX))
        payload["i"] if now < Time.at(payload["e"])
      rescue ActiveSupport::MessageVerifier::InvalidSignature
        nil
      end

      # Whether this is meant to be a guest pass. Says nothing about its
      # signature. Compared as bytes: start_with? raises on some encodings.
      def self.shape?(token) = token.is_a?(String) && token.b.start_with?(PREFIX)

      # Built here and not with Rails.application.message_verifier, which takes
      # no options: its messages are not URL-safe, and changing that would change
      # every verifier in the app. The key is derived the same way.
      def self.verifier
        key = Rails.application.key_generator.generate_key(PURPOSE)
        ActiveSupport::MessageVerifier.new(key, digest: "SHA256", serializer: :json, url_safe: true)
      end

      private_class_method :verifier
    end
  end
end
