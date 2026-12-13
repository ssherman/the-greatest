require "test_helper"

module Services
  module Lists
    module Audits
      class ReleaseTest < ActiveSupport::TestCase
        setup do
          @user = users(:admin_user)
          @other = users(:regular_user)
          @audit = Start.call(user: @user, list: lists(:approved_list)).data[:audit]
        end

        test "the holder can release, with a note" do
          result = Release.call(audit: @audit, user: @user, note: "giving up")
          assert result.success?
          assert @audit.reload.released?
          assert_equal "giving up", @audit.note
          assert_not_nil @audit.finished_at
        end

        test "records the agent's changes on the released audit" do
          @audit.list.update!(description: "Changed by the agent")
          Release.call(audit: @audit, user: @user)
          assert @audit.reload.field_changes["fields"].key?("description")
        end

        test "another user cannot" do
          result = Release.call(audit: @audit, user: @other)
          assert_not result.success?
          assert @audit.reload.in_progress?
        end

        test "an admin can release someone else's audit" do
          assert Release.call(audit: @audit, user: @other, admin: true).success?
          assert @audit.reload.released?
        end

        test "a finished audit cannot be released" do
          result = Release.call(audit: list_audits(:books_verified_audit), user: @user, admin: true)
          assert_not result.success?
        end
        def claim_intake
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          list = ::Books::List.create!(name: "Intake", status: :unapproved)
          token = ::Services::Lists::Intake::Queue.claim(user: @user).data[:lease_token]
          [list, list.list_audits.open.sole, token]
        end

        test "intake: releasing needs the lease token" do
          list, audit, token = claim_intake
          result = Release.call(audit: audit, user: @user, lease_token: "wrong")
          refute result.success?
          assert result.data[:conflict]
          assert audit.reload.in_progress?
          assert_equal token, list.reload.lease_token
        end

        test "intake: releasing with the token clears the list's lease" do
          list, audit, token = claim_intake
          assert Release.call(audit: audit, user: @user, lease_token: token).success?
          assert audit.reload.released?
          assert_nil list.reload.lease_token
        end

        test "intake: an admin release needs no token and clears the list's lease" do
          list, audit, _token = claim_intake
          assert Release.call(audit: audit, user: @other, admin: true).success?
          assert audit.reload.released?
          assert_nil list.reload.lease_token
        end

        test "locks the list row before the audit row" do
          _list, audit, token = claim_intake
          locks = []
          sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            locks << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?("FOR UPDATE")
          end
          Release.call(audit: audit, user: @user, lease_token: token)
          ActiveSupport::Notifications.unsubscribe(sub)
          assert_operator locks.index("lists"), :<, locks.index("list_audits")
        end
      end
    end
  end
end
