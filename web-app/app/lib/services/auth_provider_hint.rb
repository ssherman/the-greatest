# Which social provider an address signs in with, for someone about to use the
# wrong button: {provider:, label:}, or nil.
#
# nil covers a password account and no account alike. Only OAuth providers are
# revealed, not password accounts (to avoid email enumeration).
module Services
  class AuthProviderHint
    def self.call(email)
      return if email.blank?

      user = User.find_by("LOWER(email) = ?", email.downcase)

      # .all, not enabled: a provider whose button is turned off still
      # has users who need this hint. 1,521 Apple accounts are in exactly that
      # position, and the legacy site can still mint their tokens.
      registry = AuthProviderRegistry.all
      return unless user && registry.key?(user.external_provider)

      # The registry label, not the enum name capitalised -- otherwise X reads
      # as "Twitter" and names a button that does not exist.
      {provider: user.external_provider, label: registry.fetch(user.external_provider).fetch("label")}
    end
  end
end
