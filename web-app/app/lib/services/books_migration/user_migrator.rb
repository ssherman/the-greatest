module Services
  module BooksMigration
    # Legacy users -> global User, preserving id. Bulk upsert_all bypasses the
    # after_create :create_default_user_lists callback (would create ~12 lists/user)
    # and the email presence validation, so email-less V1 OAuth logins migrate
    # faithfully. An address another account already holds fails the run: the
    # database allows one account per address. Legacy created_at/updated_at
    # are preserved (record_timestamps? = false). The legacy OAuth identity is kept for
    # a future claiming flow: external_provider_uid, the migrated flag (legacy_migrated),
    # and the raw V1 blob (legacy_v1_data <- old_user_data). Enums copy as raw ints,
    # except role: a new user is always inserted as :user, and staff roles are
    # granted here.
    #
    # Accounts are maintained here, so a row that already exists keeps its sign-in
    # identity (auth_uid, email, email_verified, external_provider_uid, auth_data,
    # provider_data, external_provider) and its role whatever legacy holds: none
    # of them is in the update list (on_duplicate below), and that includes a
    # blank auth_uid. One blank is filled, never replaced: stripe_customer_id,
    # because a legacy subscriber's membership attaches through it
    # (Billing::ReconcileCustomer#resolve_user). Profile fields follow whichever
    # side changed last (updated_at), so what a sign-in here wrote is not rewound
    # by an older legacy row.
    #
    # A row new to users is never inserted with a uid another account already
    # holds, or that another new row in the same batch carries: that would make a
    # sign-in uid ambiguous. Such a row is inserted with a blank auth_uid and counted
    # in the result as blanked_auth_uids. Blank uids are never "shared", and uids are
    # compared exactly because Firebase uids are case-sensitive.
    class UserMigrator < BulkUpsertMigrator
      PROFILE_COLUMNS = %w[name display_name photo_url sign_in_count last_sign_in_at legacy_v1_data legacy_migrated].freeze

      ON_DUPLICATE = begin
        blank = ->(column) { "NULLIF(BTRIM(#{column}), '') IS NULL" }
        profile = PROFILE_COLUMNS.map do |column|
          "#{column} = CASE WHEN EXCLUDED.updated_at > users.updated_at THEN EXCLUDED.#{column} ELSE users.#{column} END"
        end
        [
          "stripe_customer_id = CASE WHEN #{blank["users.stripe_customer_id"]} " \
            "THEN NULLIF(BTRIM(EXCLUDED.stripe_customer_id), '') ELSE users.stripe_customer_id END",
          *profile,
          "updated_at = GREATEST(users.updated_at, EXCLUDED.updated_at)"
        ].join(", ").freeze
      end

      private

      def preload_context
        @blanked_auth_uids = 0
      end

      def extra_result_data
        {blanked_auth_uids: @blanked_auth_uids}
      end

      def flush(rows)
        super(blank_shared_auth_uids(rows))
      end

      def blank_shared_auth_uids(rows)
        existing_ids = User.where(id: rows.map { |r| r[:id] }).pluck(:id).to_set
        uids = rows.filter_map { |r| r[:auth_uid].presence }.uniq
        holders = User.where(auth_uid: uids).pluck(:id, :auth_uid)
        held_by = holders.group_by(&:last).transform_values { |pairs| pairs.map(&:first) }
        batch_counts = rows.reject { |r| existing_ids.include?(r[:id]) }.filter_map { |r| r[:auth_uid].presence }.tally

        rows.map do |row|
          uid = row[:auth_uid]
          next row if uid.blank? || existing_ids.include?(row[:id])
          shared = held_by.fetch(uid, []).any? { |id| id != row[:id] } || batch_counts[uid] > 1
          next row unless shared

          @blanked_auth_uids += 1
          row.merge(auth_uid: nil)
        end
      end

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
