require "test_helper"

module Services
  module Lists
    module Intake
      class RejectTest < ActiveSupport::TestCase
        setup do
          @admin = users(:admin_user)
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          @list = ::Books::List.create!(name: "Waiting", status: :unapproved)
          @token = Queue.claim(user: @admin).data[:lease_token]
        end

        def reject(**opts)
          Reject.call(list: @list, user: @admin, reason: "Not a real list", lease_token: @token, **opts)
        end

        test "rejects, clears the lease and releases the audit with the reason" do
          result = reject
          assert result.success?
          @list.reload
          assert @list.rejected?
          assert_nil @list.lease_token
          audit = @list.list_audits.order(:id).last
          assert audit.released?
          assert_equal "Not a real list", audit.note
        end

        test "names the duplicate in the audit note" do
          other = ::Books::List.create!(name: "Original", status: :active)
          assert reject(duplicate_of_list_id: other.id).success?
          assert_includes @list.list_audits.last.note, "duplicate of list #{other.id}"
        end

        test "a blank reason is invalid" do
          assert_equal :invalid, reject(reason: " ").errors.first[:code]
          assert @list.reload.unapproved?
        end

        test "a duplicate of itself or of nothing is invalid" do
          assert_equal :invalid, reject(duplicate_of_list_id: @list.id).errors.first[:code]
          assert_equal :invalid, reject(duplicate_of_list_id: 0).errors.first[:code]
        end

        test "a wrong token is a conflict" do
          assert_equal :conflict, reject(lease_token: "nope").errors.first[:code]
          assert @list.reload.unapproved?
        end

        test "a list never claimed is a conflict" do
          other = ::Books::List.create!(name: "Never claimed", status: :unapproved)
          assert_equal :conflict, reject(list: other, lease_token: "x").errors.first[:code]
        end

        test "an expired lease is a conflict" do
          travel 3.hours + 1.minute do
            assert_equal :conflict, reject.errors.first[:code]
          end
          assert @list.reload.unapproved?
        end
      end
    end
  end
end
