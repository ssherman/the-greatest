require "test_helper"

module Services
  module WorkQueue
    class LeaseTest < ActiveSupport::TestCase
      Row = Struct.new(:lease_token, :lease_expires_at)

      test "lease_failure is nil for admin_ui whatever the token" do
        assert_nil Lease.lease_failure(Row.new("a", 1.hour.ago), "zzz", "admin_ui")
        assert_nil Lease.lease_failure(Row.new(nil, nil), nil, "admin_ui")
      end

      test "lease_failure is a conflict for api on a wrong, nil or expired token" do
        live = Row.new("a", 10.minutes.from_now)
        assert_equal :conflict, Lease.lease_failure(live, "b", "api").errors.first[:code]
        assert_equal :conflict, Lease.lease_failure(live, nil, "api").errors.first[:code]
        assert_equal :conflict, Lease.lease_failure(Row.new("a", 1.minute.ago), "a", "api").errors.first[:code]
      end

      test "lease_failure is nil for api on the live matching token" do
        assert_nil Lease.lease_failure(Row.new("a", 10.minutes.from_now), "a", "api")
      end

      test "guard with api excludes a row whose token changed" do
        ::Books::BookSubmission.delete_all
        row = ::Books::BookSubmission.create!(
          user: users(:regular_user), user_list: user_lists(:regular_user_books_read), input_method: :goodreads,
          goodreads_book_id: 7_999_001, fingerprint: SecureRandom.hex(4), status: :added, review_status: :pending,
          lease_token: "new", lease_expires_at: 10.minutes.from_now
        )
        relation = ::Books::BookSubmission.where(id: row.id)

        assert_empty Lease.guard(relation, "old", "api")
        assert_equal [row.id], Lease.guard(relation, "new", "api").pluck(:id)
        assert_equal [row.id], Lease.guard(relation, "old", "admin_ui").pluck(:id)
      end

      test "a symbol via is checked like the string and an unknown via raises" do
        live = Row.new("a", 10.minutes.from_now)
        assert_equal :conflict, Lease.lease_failure(live, "b", :api).errors.first[:code]
        assert_nil Lease.lease_failure(live, "b", :admin_ui)
        assert_raises(ArgumentError) { Lease.lease_failure(live, "a", "x") }
        assert_raises(ArgumentError) { Lease.guard(::Books::BookSubmission.none, "a", nil) }
      end

      test "guard with a symbol api excludes a row whose token changed" do
        ::Books::BookSubmission.delete_all
        row = ::Books::BookSubmission.create!(
          user: users(:regular_user), user_list: user_lists(:regular_user_books_read), input_method: :goodreads,
          goodreads_book_id: 7_999_002, fingerprint: SecureRandom.hex(4), status: :added, review_status: :pending,
          lease_token: "new", lease_expires_at: 10.minutes.from_now
        )

        assert_empty Lease.guard(::Books::BookSubmission.where(id: row.id), "old", :api)
      end

      test "released clears the lease columns" do
        assert_equal({lease_token: nil, lease_expires_at: nil}, Lease.released)
      end

      test "note_failure rejects a missing, overlong or NUL note" do
        assert_equal :invalid, Lease.note_failure(nil, required: true).errors.first[:code]
        assert_equal :invalid, Lease.note_failure("a" * 1_001, required: true).errors.first[:code]
        assert_equal :invalid, Lease.note_failure("a\u0000b", required: true).errors.first[:code]
        assert_nil Lease.note_failure("fine", required: true)
        assert_nil Lease.note_failure(nil, required: false)
      end

      test "via! raises on an unknown via and returns a known one" do
        assert_raises(ArgumentError) { Lease.via!("x") }
        assert_equal "api", Lease.via!(:api)
      end
    end
  end
end
