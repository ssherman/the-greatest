# Finds or creates the User a verified Firebase token belongs to.
#
# The lookup order is the security boundary:
#
#   0. account_kind: service rows are excluded from every step below.
#   1. auth_uid == the token's `sub`. Exact, and it came out of a signature.
#      One matching row is the answer. Several rows sharing the uid are chosen
#      among deterministically, or refused. If every row holds the same
#      address they are one person's duplicates: a row holding their data
#      beats an empty one, then the newest sign-in wins (then lowest id),
#      whatever the token says. Otherwise only a TRUSTED
#      email may pick, and only among rows holding that address (same
#      tie-break). An untrusted, missing, or unmatched email raises
#      AmbiguousAccount -- never a guess, never the email-link path below, and
#      never a new row.
#   2. a VERIFIED email. Control of an address proves ownership of the account
#      that uses it, so this relinks -- a V1 user imported under one uid who
#      later signs in with Google presents a different sub, and refusing would
#      lock them out of their own data.
#   3. an UNTRUSTED email that matches an existing account is refused outright.
#      This is the takeover route: anyone can create a Firebase password account
#      for someone else's address, and the previous version matched on email
#      unconditionally and then update!'d that row.
#
#      "Trusted" is broader than "verified" on purpose. A real OAuth provider
#      already proved ownership at signup, and X does so without ever sending
#      an email_verified flag -- so gating on the flag alone would send every
#      returning X user to a verification wall. See
#      AuthenticationService::TRUSTED_EMAIL_PROVIDERS. password is not on that
#      list and never will be.
#   4. otherwise, create.
module Services
  class UserAuthenticationService
    # Raised at step 3. Callers turn this into "verify your email, then sign in
    # again" -- never into a new account, and never into a link.
    class UnverifiedEmailConflict < StandardError; end

    # Raised at step 1 when several rows share the uid and the token cannot
    # single one out. Callers refuse the sign-in; nothing is written.
    class AmbiguousAccount < StandardError; end

    # What makes one of a person's duplicate rows worth signing in to. The
    # default lists every row gets, and its sessions, are not evidence of use.
    OWNED_DATA = %i[
      user_list_items reviews saved_searches memberships goodreads_imports
      books_reading_goals ranking_configurations
    ].freeze

    def self.call(provider_data:, signup_domain: nil, email_resolver: nil)
      new(provider_data, signup_domain, email_resolver).call
    end

    def initialize(provider_data, signup_domain = nil, email_resolver = nil)
      @provider_data = provider_data
      @signup_domain = signup_domain
      @email_resolver = email_resolver
    end

    def call
      raise ArgumentError, "provider is required in provider_data" if provider.blank?
      raise ArgumentError, "user_id is required in provider_data" if uid.blank?

      user = find_user
      user ? update_existing(user) : build_new
    end

    private

    attr_reader :provider_data, :signup_domain, :email_resolver

    def uid = provider_data[:user_id]
    def provider = provider_data[:provider]
    def provider_uid = provider_data[:provider_uid]

    # Lazily resolved, and memoised so one sign-in costs at most one lookup.
    #
    # Unless several rows share the uid (see select_among, which does read it),
    # find_user returns on the auth_uid match before reading this, so a
    # returning user whose row already has an address never triggers the
    # resolver at all -- update_existing's `user.email.presence ||` short-
    # circuits before fillable_email is reached. A uid-matched row with a
    # BLANK email does resolve, which is the point: that fill is the only way
    # an email-less OAuth row ever becomes linkable to the same human's other
    # providers.
    #
    # defined? rather than ||=, so a resolved nil is cached instead of
    # re-resolving on every call.
    def email
      return @email if defined?(@email)

      raw = email_resolver ? email_resolver.call : provider_data[:email]
      @email = raw.presence&.downcase
    end

    def email_verified? = provider_data[:email_verified] == true
    def email_trusted? = provider_data[:email_trusted] == true

    def find_user
      # .person on both lookups: a service account (account_kind: service) holds
      # API tokens and must never be reachable through sign-in. Scoping here makes
      # it invisible to the uid AND the email path, rather than merely unlikely
      # to match -- the email path is the documented takeover route.
      by_uid = User.person.where(auth_uid: uid).order(:id).to_a
      return by_uid.first if by_uid.size == 1
      return select_among(by_uid) if by_uid.size > 1
      return nil if email.nil?

      # .order(:id).first, not find_by: the database currently holds
      # case-insensitively duplicate email rows, and this lookup sits on the
      # security boundary (see the class comment). Without an explicit order,
      # which row wins is Postgres's choice and can change between query plans.
      by_email = User.person.where("LOWER(email) = ?", email).order(:id).first
      return nil if by_email.nil?
      raise UnverifiedEmailConflict, "untrusted email matches an existing account" unless email_trusted?

      by_email
    end

    # Several rows share the uid. When they all hold one non-blank address
    # they are the same person's duplicates: take the best one without reading
    # the token's email (so the resolver is not called). Otherwise only
    # an address the provider vouched for may choose between them, and only
    # among the rows that hold it; anything else refuses rather than guessing.
    # That path reads the memoised `email`, so the resolver runs at most once.
    def select_among(rows)
      row_emails = rows.map { |row| row.email.to_s.strip.downcase }
      return best_duplicate(rows) if row_emails.none?(&:blank?) && row_emails.uniq.size == 1

      matches = (email_trusted? && email) ? rows.select { |row| row.email.to_s.downcase == email } : []
      if matches.empty?
        raise AmbiguousAccount, "uid #{uid.to_s[0, 6]} matches #{rows.size} accounts"
      end

      best_duplicate(matches)
    end

    # Data before recency: the empty duplicate can be the newer one (its owner
    # used music or games before their books account was copied in), and signing
    # them in to it would hide everything they own.
    def best_duplicate(rows)
      rows.min_by do |row|
        [owns_data?(row) ? 0 : 1, row.last_sign_in_at ? 0 : 1, -(row.last_sign_in_at&.to_f || 0), row.id]
      end
    end

    def owns_data?(row) = OWNED_DATA.any? { |name| row.public_send(name).exists? }

    def update_existing(user)
      # Fill a blank, never overwrite -- for both email and
      # external_provider_uid. Rewriting the address an account is known by
      # would be an account-takeover primitive; filling a blank is not, and
      # it is the only way an email-less OAuth row (X supplies no address for
      # roughly 4% of sign-ins, and 20,063 legacy rows have none) ever
      # becomes linkable to the same human's other providers.
      # external_provider_uid gets the identical treatment for the identical
      # reason: a row may already hold a legacy provider id (X's especially,
      # since it is the only globally stable one -- see F5), and a later
      # sign-in with a different provider must not clobber it with THAT
      # provider's id.
      #
      # The email fill is also gated on email_trusted?, not just on the row being
      # uid-matched. Without that gate, an attacker holding an email-less
      # OAuth row could link a password credential to the same Firebase user
      # with any unclaimed address and have this fill write it onto their row
      # on the next sign-in -- and that address then becomes what a LATER
      # trusted sign-in matches on in find_user. Every legitimate case in the
      # design (X, Google, Apple, Facebook, and a verified password sign-in)
      # is trusted, so this gate changes no real behaviour.
      #
      # The fill is skippable, though: this uid-matched row can be blank
      # while the token's address already belongs to a different row (the
      # class comment above notes the table holds case-insensitive
      # duplicates), and writing it here would hit :email's uniqueness
      # validation and fail the whole sign-in. The person already
      # authenticated and matched by uid -- failing that to protect an
      # optional convenience would invert the priority, so a collision just
      # leaves the row exactly as blank as it already was.
      user.update!(
        email: user.email.presence || (email_trusted? ? fillable_email(user) : nil),
        auth_uid: uid,
        external_provider_uid: user.external_provider_uid.presence || provider_uid,
        display_name: provider_data[:name].presence || user.display_name,
        photo_url: provider_data[:picture].presence || user.photo_url,
        external_provider: provider,
        email_verified: email_verified? || user.email_verified,
        last_sign_in_at: Time.current,
        sign_in_count: (user.sign_in_count || 0) + 1
      )
      persist_provider_data(user)
    end

    # The token's email, unless a different row already has it. Case-
    # insensitive, matching find_user's own lookup style. Self-excluding so
    # this reads correctly standing alone -- the only caller already
    # guarantees user.email is blank, so self-exclusion can't change the
    # result today, but the method shouldn't depend on that to be correct.
    def fillable_email(user)
      return nil if email.nil?
      return nil if User.where("LOWER(email) = ?", email).where.not(id: user.id).exists?

      email
    end

    def build_new
      user = User.new(
        email: email,
        auth_uid: uid,
        external_provider_uid: provider_uid,
        display_name: provider_data[:name],
        photo_url: provider_data[:picture],
        external_provider: provider,
        email_verified: email_verified?,
        original_signup_domain: signup_domain,
        role: :user,
        last_sign_in_at: Time.current,
        sign_in_count: 1
      )
      persist_provider_data(user)
    end

    def persist_provider_data(user)
      user.provider_data ||= {}
      user.provider_data[provider.to_s] = provider_data
      user.save!
      user
    end
  end
end
