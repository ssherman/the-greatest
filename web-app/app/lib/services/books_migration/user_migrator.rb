module Services
  module BooksMigration
    # Legacy users -> global User, preserving id. Bulk upsert_all bypasses the
    # after_create :create_default_user_lists callback (would create ~12 lists/user)
    # and the email presence/uniqueness validations, so email-less V1 OAuth logins
    # and the few duplicate-email rows migrate faithfully. Legacy created_at/updated_at
    # are preserved (record_timestamps? = false). The legacy OAuth identity is kept for
    # a future claiming flow: external_provider_uid, the migrated flag (legacy_migrated),
    # and the raw V1 blob (legacy_v1_data <- old_user_data). Enums copy as raw ints,
    # except role: a new user is always inserted as :user, and staff roles are
    # granted here.
    #
    # Accounts are maintained here, so a row that already exists keeps its sign-in
    # identity (auth_uid, email, email_verified, external_provider_uid, auth_data,
    # provider_data, external_provider) and its role whatever legacy holds
    # (on_duplicate below). Two blanks are filled, never replaced:
    #   - auth_uid, only for a :user row with no domain role, no email here and
    #     none on legacy, and only with a uid no other row here holds. Sign-in
    #     cannot link those accounts by email, so the uid legacy recorded is their
    #     only link to the account here.
    #   - stripe_customer_id. A legacy subscriber's membership attaches through it
    #     (Billing::ReconcileCustomer#resolve_user).
    # Profile fields follow whichever side changed last (updated_at), so what a
    # sign-in here wrote is not rewound by an older legacy row.
    class UserMigrator < BulkUpsertMigrator
      PROFILE_COLUMNS = %w[name display_name photo_url sign_in_count last_sign_in_at legacy_v1_data legacy_migrated].freeze

      ON_DUPLICATE = begin
        blank = ->(column) { "NULLIF(BTRIM(#{column}), '') IS NULL" }
        profile = PROFILE_COLUMNS.map do |column|
          "#{column} = CASE WHEN EXCLUDED.updated_at > users.updated_at THEN EXCLUDED.#{column} ELSE users.#{column} END"
        end
        [
          "auth_uid = CASE WHEN #{blank["users.auth_uid"]} AND #{blank["users.email"]} AND #{blank["EXCLUDED.email"]} " \
            "AND users.role = #{User.roles.fetch(:user)} " \
            "AND NOT EXISTS (SELECT 1 FROM domain_roles WHERE domain_roles.user_id = users.id) " \
            "AND NOT EXISTS (SELECT 1 FROM users holder WHERE holder.auth_uid = BTRIM(EXCLUDED.auth_uid)) " \
            "THEN COALESCE(NULLIF(BTRIM(EXCLUDED.auth_uid), ''), users.auth_uid) ELSE users.auth_uid END",
          "stripe_customer_id = CASE WHEN #{blank["users.stripe_customer_id"]} " \
            "THEN NULLIF(BTRIM(EXCLUDED.stripe_customer_id), '') ELSE users.stripe_customer_id END",
          *profile,
          "updated_at = GREATEST(users.updated_at, EXCLUDED.updated_at)"
        ].join(", ").freeze
      end

      private

      def on_duplicate
        Arel.sql(ON_DUPLICATE)
      end

      def legacy_model
        LegacyBooks::User
      end

      def model_key
        "User"
      end

      def target_model
        User
      end

      def unique_by
        :id
      end

      def record_timestamps?
        false
      end

      def build_rows(attrs)
        Services::BooksMigration.raise_if_at_ceiling!("users", attrs["id"])

        [{
          id: attrs["id"],
          email: attrs["email"],
          name: attrs["name"],
          display_name: attrs["display_name"],
          photo_url: attrs["photo_url"],
          auth_uid: attrs["auth_uid"],
          auth_data: attrs["auth_data"],
          provider_data: parse_provider_data(attrs["provider_data"]),
          email_verified: attrs["email_verified"],
          external_provider: attrs["external_provider"],
          role: User.roles.fetch(:user),
          sign_in_count: attrs["sign_in_count"],
          last_sign_in_at: attrs["last_sign_in_at"],
          stripe_customer_id: attrs["stripe_customer_id"],
          external_provider_uid: attrs["external_provider_uid"],
          legacy_migrated: attrs["migrated"],
          legacy_v1_data: attrs["old_user_data"],
          created_at: attrs["created_at"],
          updated_at: attrs["updated_at"]
        }]
      end

      # Legacy provider_data is a JSON string, but the new column uses
      # `serialize coder: JSON`, so upsert_all must receive the already-parsed
      # Hash (passing the raw string double-encodes it). Blank/nil -> nil; a
      # malformed JSON string raises (the base rescue names the legacy id and
      # aborts the run, which is idempotent-resumable).
      #
      # Legacy wrote some provider_data with the same key twice (2,797 users as
      # of 2026-11-12). json 3 raises on that where json 2 kept the last value,
      # which failed the sync's users step; allow_duplicate_key keeps the old result.
      def parse_provider_data(value)
        return nil if value.blank?
        JSON.parse(value, allow_duplicate_key: true)
      end
    end
  end
end
