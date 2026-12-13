require "test_helper"

module Services
  module Lists
    module Intake
      class SkipTest < ActiveSupport::TestCase
        setup do
          @admin = users(:admin_user)
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          @list = ::Books::List.create!(name: "Waiting", status: :unapproved)
          @token = Queue.claim(user: @admin).data[:lease_token]
        end

        def skip(**opts)
          Skip.call(list: @list, user: @admin, reason: "Needs a person", lease_token: @token, **opts)
        end

        test "hands the list to a person and releases the audit" do
          assert skip.success?
          @list.reload
          assert @list.needs_human_at
          assert @list.unapproved?
          assert_nil @list.lease_token
          audit = @list.list_audits.last
          assert audit.released?
          assert_equal "Needs a person", audit.note
        end

        test "the released audit keeps what the agent changed" do
          @list.update!(description: "Agent wrote this")
          assert skip.success?
          audit = @list.list_audits.last
          assert audit.field_changes["fields"].key?("description"), audit.field_changes.inspect
        end

        test "a blank reason is invalid" do
          assert_equal :invalid, skip(reason: "").errors.first[:code]
          assert_nil @list.reload.needs_human_at
        end

        test "a wrong token is a conflict" do
          assert_equal :conflict, skip(lease_token: "nope").errors.first[:code]
          assert_nil @list.reload.needs_human_at
        end

        test "an expired lease is a conflict" do
          travel 3.hours + 1.minute do
            assert_equal :conflict, skip.errors.first[:code]
          end
          assert_nil @list.reload.needs_human_at
        end
      end
    end
  end
end
