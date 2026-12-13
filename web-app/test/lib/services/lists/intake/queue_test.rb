require "test_helper"

module Services
  module Lists
    module Intake
      class QueueTest < ActiveSupport::TestCase
        setup do
          @admin = users(:admin_user)
          # Start from an empty intake queue so only the lists built here count.
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          @waiting = ::Books::List.create!(name: "Waiting", status: :unapproved)
        end

        test "claimable holds unapproved books lists only" do
          out = [
            ::Books::List.create!(name: "Active", status: :active),
            ::Books::List.create!(name: "Rejected", status: :rejected),
            ::Books::List.create!(name: "Generated", status: :unapproved, auto_generated_kind: :user_favorites, auto_generated_year: 2026),
            ::Books::List.create!(name: "Activating", status: :unapproved, activate_after_audit: true),
            ::Books::List.create!(name: "Human", status: :unapproved, needs_human_at: Time.current),
            ::Books::List.create!(name: "Wizard", status: :unapproved, wizard_state: {"step" => "parse"}),
            ::Games::List.create!(name: "Game", status: :unapproved),
            ::Books::List.create!(name: "Audited", status: :unapproved)
          ]
          ListAudit.create!(list: out.last, user: @admin, status: :in_progress, started_at: Time.current, lease_expires_at: 1.hour.from_now, before: {})

          ids = [@waiting.id] + out.map(&:id)
          assert_equal [@waiting.id], Queue.claimable.where(id: ids).pluck(:id)
        end

        test "reader submissions come first, oldest first, then the backlog by id" do
          backlog = @waiting
          by_only = ::Books::List.create!(name: "By only", status: :unapproved, submitted_by_id: @admin.id)
          by_only.update_columns(created_at: 2.days.ago)
          at_set = ::Books::List.create!(name: "At set", status: :unapproved, submitted_at: 1.day.ago)

          ordered = Queue.claimable.order(*Queue.definition(user: @admin).order).pluck(:id)
          assert_equal [by_only.id, at_set.id, backlog.id], ordered
        end

        test "claim leases one list for three hours and opens an audit on it" do
          result = Queue.claim(user: @admin)
          list = result.data[:items].sole.reload
          assert_equal result.data[:lease_token], list.lease_token
          assert_in_delta 3.hours.from_now, list.lease_expires_at, 5.seconds
          assert list.items_need_revision
          audit = list.list_audits.open.sole
          assert_equal @admin.id, audit.user_id
          refute list.activate_after_audit
        end

        test "claim refuses a limit outside 1 to 3" do
          assert_equal :invalid, Queue.claim(user: @admin, limit: 4).errors.first[:code]
          assert_equal :invalid, Queue.claim(user: @admin, limit: 0).errors.first[:code]
        end

        test "a list handed out three times unanswered goes to a person and its audit is released" do
          @waiting.update!(claims: 3)
          audit = ListAudit.create!(list: @waiting, user: @admin, status: :in_progress, started_at: 4.hours.ago, lease_expires_at: 1.hour.ago, before: {})
          Queue.claim(user: @admin)
          assert @waiting.reload.needs_human_at
          assert_nil @waiting.lease_token
          audit.reload
          assert audit.released?
          assert_equal Queue::ABANDONED, audit.note
        end

        test "one-list claim takes a list handed to a person and resets it" do
          @waiting.update!(needs_human_at: 1.day.ago, claims: 3)
          result = Queue.claim(user: @admin, list_id: @waiting.id)
          assert_equal [@waiting.id], result.data[:items].map(&:id)
          assert_nil @waiting.reload.needs_human_at
          assert_equal 1, @waiting.claims
        end

        test "one-list claim on a held list is a conflict and resets nothing" do
          Queue.claim(user: @admin, list_id: @waiting.id)
          @waiting.update_columns(needs_human_at: 1.day.ago)
          result = Queue.claim(user: @admin, list_id: @waiting.id)
          assert_equal :conflict, result.errors.first[:code]
          assert @waiting.reload.needs_human_at
        end

        test "one-list claim refuses a list the new-lists prompt made" do
          @waiting.update!(activate_after_audit: true)
          assert_equal :conflict, Queue.claim(user: @admin, list_id: @waiting.id).errors.first[:code]
        end

        test "one-list claim refuses a missing or out-of-scope list" do
          game = ::Games::List.create!(name: "Game", status: :unapproved)
          assert_equal :conflict, Queue.claim(user: @admin, list_id: game.id).errors.first[:code]
          assert_equal :conflict, Queue.claim(user: @admin, list_id: 0).errors.first[:code]
        end

        test "counts" do
          ::Books::List.create!(name: "Submitted", status: :unapproved, submitted_at: 1.day.ago)
          ::Books::List.create!(name: "Human", status: :unapproved, needs_human_at: Time.current)
          held = ::Books::List.create!(name: "Leased", status: :unapproved)
          held.update_columns(lease_token: "t", lease_expires_at: 1.hour.from_now)

          assert_equal({waiting: 2, submissions: 1, needs_human: 1}, Queue.counts)
        end

        test "held? is true while a lease token is present, live or expired" do
          assert_not Queue.held?(@waiting)
          @waiting.update_columns(lease_token: "t", lease_expires_at: 1.hour.ago)
          assert Queue.held?(@waiting)
        end

        test "return_to_queue clears needs_human_at and claims" do
          @waiting.update!(needs_human_at: 1.day.ago, claims: 3)
          Queue.return_to_queue(@waiting)
          @waiting.reload
          assert_nil @waiting.needs_human_at
          assert_equal 0, @waiting.claims
        end
      end
    end
  end
end
