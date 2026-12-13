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
          assert_equal [@waiting.id], ::Services::Lists::Intake::Queue.claimable.where(id: ids).pluck(:id)
        end

        test "reader submissions come first, oldest first, then the backlog by id" do
          backlog = @waiting
          by_only = ::Books::List.create!(name: "By only", status: :unapproved, submitted_by_id: @admin.id)
          by_only.update_columns(created_at: 2.days.ago)
          at_set = ::Books::List.create!(name: "At set", status: :unapproved, submitted_at: 1.day.ago)

          ordered = ::Services::Lists::Intake::Queue.claimable.order(*::Services::Lists::Intake::Queue.definition(user: @admin).order).pluck(:id)
          assert_equal [by_only.id, at_set.id, backlog.id], ordered

          newer = ::Books::List.create!(name: "Backlog newer id", status: :unapproved)
          newer.update_columns(created_at: 10.days.ago)
          ordered = ::Services::Lists::Intake::Queue.claimable.order(*::Services::Lists::Intake::Queue.definition(user: @admin).order).pluck(:id)
          assert_equal [by_only.id, at_set.id, backlog.id, newer.id], ordered
        end

        test "claim leases one list for three hours and opens an audit on it" do
          result = ::Services::Lists::Intake::Queue.claim(user: @admin)
          list = result.data[:items].sole.reload
          assert_equal result.data[:lease_token], list.lease_token
          assert_in_delta 3.hours.from_now, list.lease_expires_at, 5.seconds
          assert list.items_need_revision
          audit = list.list_audits.open.sole
          assert_equal @admin.id, audit.user_id
          refute list.activate_after_audit
        end

        test "claim refuses a limit outside 1 to 3" do
          assert_equal :invalid, ::Services::Lists::Intake::Queue.claim(user: @admin, limit: 4).errors.first[:code]
          assert_equal :invalid, ::Services::Lists::Intake::Queue.claim(user: @admin, limit: 0).errors.first[:code]
        end

        test "a list handed out three times unanswered goes to a person and its audit is released" do
          @waiting.update!(claims: 3)
          audit = ListAudit.create!(list: @waiting, user: @admin, status: :in_progress, started_at: 4.hours.ago, lease_expires_at: 1.hour.ago, before: {})
          ::Services::Lists::Intake::Queue.claim(user: @admin)
          assert @waiting.reload.needs_human_at
          assert_nil @waiting.lease_token
          audit.reload
          assert audit.released?
          assert_equal Queue::ABANDONED, audit.note
        end

        test "one-list claim takes a list handed to a person and resets it" do
          @waiting.update!(needs_human_at: 1.day.ago, claims: 3)
          result = ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: @waiting.id)
          assert_equal [@waiting.id], result.data[:items].map(&:id)
          assert_nil @waiting.reload.needs_human_at
          assert_equal 1, @waiting.claims
        end

        test "one-list claim on a held list is a conflict and resets nothing" do
          ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: @waiting.id)
          @waiting.update_columns(needs_human_at: 1.day.ago)
          result = ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: @waiting.id)
          assert_equal :conflict, result.errors.first[:code]
          assert @waiting.reload.needs_human_at
        end

        test "one-list claim refuses a list the new-lists prompt made" do
          @waiting.update!(activate_after_audit: true)
          assert_equal :conflict, ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: @waiting.id).errors.first[:code]
        end

        test "one-list claim refuses a missing or out-of-scope list" do
          game = ::Games::List.create!(name: "Game", status: :unapproved)
          assert_equal :conflict, ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: game.id).errors.first[:code]
          assert_equal :conflict, ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: 0).errors.first[:code]
        end

        test "a failed audit start undoes the claim completely" do
          @waiting.update_columns(claims: 1)
          failure = ::Services::Lists::Audits::Start::Result.new(success?: false, data: nil, errors: ["no"])
          ::Services::Lists::Audits::Start.stubs(:call).returns(failure)

          result = ::Services::Lists::Intake::Queue.claim(user: @admin)

          assert_empty result.data[:items]
          @waiting.reload
          assert_nil @waiting.lease_token
          assert_nil @waiting.claimed_by_id
          assert_equal 1, @waiting.claims
          assert_not @waiting.items_need_revision
        end

        test "a list with a live audit is neither handed out nor given up on, and its audit stays open" do
          @waiting.update!(claims: 3)
          live = ListAudit.create!(list: @waiting, user: @admin, status: :in_progress, started_at: 1.hour.ago, lease_expires_at: 1.hour.from_now, before: {})

          result = ::Services::Lists::Intake::Queue.claim(user: @admin)

          assert_not_includes result.data[:items].map(&:id), @waiting.id
          assert live.reload.in_progress?
          assert_nil @waiting.reload.needs_human_at
        end

        test "a conflicting one-list claim leaves a person's list untouched" do
          @waiting.update!(needs_human_at: 1.day.ago, claims: 3)
          ::Services::Lists::Audits::Start.stubs(:call).returns(
            ::Services::Lists::Audits::Start::Result.new(success?: false, data: nil, errors: ["no"])
          )

          result = ::Services::Lists::Intake::Queue.claim(user: @admin, list_id: @waiting.id)

          assert_equal :conflict, result.errors.first[:code]
          @waiting.reload
          assert @waiting.needs_human_at
          assert_equal 3, @waiting.claims
        end

        test "counts" do
          ::Books::List.create!(name: "Submitted", status: :unapproved, submitted_at: 1.day.ago)
          ::Books::List.create!(name: "Human", status: :unapproved, needs_human_at: Time.current)
          held = ::Books::List.create!(name: "Leased", status: :unapproved)
          held.update_columns(lease_token: "t", lease_expires_at: 1.hour.from_now)

          assert_equal({waiting: 2, submissions: 1, needs_human: 1}, ::Services::Lists::Intake::Queue.counts)
        end

        test "held? is true while a lease token is present, live or expired" do
          assert_not ::Services::Lists::Intake::Queue.held?(@waiting)
          @waiting.update_columns(lease_token: "t", lease_expires_at: 1.hour.ago)
          assert ::Services::Lists::Intake::Queue.held?(@waiting)
        end

        test "held? is false once a person has moved the list off unapproved" do
          @waiting.update_columns(lease_token: "t", lease_expires_at: 1.hour.ago, status: ::List.statuses[:active])
          assert_not ::Services::Lists::Intake::Queue.held?(@waiting)
        end

        test "a hand status change clears the lease and the needs-a-person flag" do
          @waiting.update_columns(lease_token: "t", lease_expires_at: 1.hour.from_now, needs_human_at: Time.current)
          @waiting.update!(status: :active)
          @waiting.reload
          assert_equal [nil, nil, nil], [@waiting.lease_token, @waiting.lease_expires_at, @waiting.needs_human_at]
        end

        test "a hand-activated claimed list can be audited and finished by the plain audit flow" do
          token = ::Services::Lists::Intake::Queue.claim(user: @admin).data[:lease_token]
          assert token
          @waiting.update!(status: :active)
          # the open intake audit is still there; the agent releases it by hand
          @waiting.list_audits.open.each { |a| a.update!(status: :released, finished_at: Time.current) }
          started = ::Services::Lists::Audits::Start.call(user: @admin, list: @waiting)
          assert started.success?, started.errors.inspect
          finished = ::Services::Lists::Audits::Finish.call(audit: started.data[:audit], user: @admin, verdict: "unverifiable", note: "n", sources: [])
          assert finished.success?, finished.errors.inspect
        end

        test "claimable_by_id? matches what a one-list claim accepts" do
          assert ::Services::Lists::Intake::Queue.claimable_by_id?(@waiting)
          @waiting.update_columns(activate_after_audit: true)
          assert_not ::Services::Lists::Intake::Queue.claimable_by_id?(@waiting)
          @waiting.update_columns(activate_after_audit: false, auto_generated_kind: 1)
          assert_not ::Services::Lists::Intake::Queue.claimable_by_id?(@waiting)
          @waiting.update_columns(auto_generated_kind: nil, wizard_state: {"step" => "x"})
          assert_not ::Services::Lists::Intake::Queue.claimable_by_id?(@waiting)
          @waiting.update_columns(wizard_state: {}, status: ::List.statuses[:active])
          assert_not ::Services::Lists::Intake::Queue.claimable_by_id?(@waiting)
        end

        test "return_to_queue clears needs_human_at and claims" do
          @waiting.update!(needs_human_at: 1.day.ago, claims: 3)
          ::Services::Lists::Intake::Queue.return_to_queue(@waiting)
          @waiting.reload
          assert_nil @waiting.needs_human_at
          assert_equal 0, @waiting.claims
        end
      end
    end
  end
end
