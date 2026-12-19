require "test_helper"

module Services
  module Lists
    module Audits
      class FinishTest < ActiveSupport::TestCase
        setup do
          @user = users(:admin_user)
          @other = users(:regular_user)
          @list = lists(:approved_list)
          @audit = Start.call(user: @user, list: @list).data[:audit]
        end

        def finish(audit: @audit, user: @user, verdict: "verified", note: "Checked", sources: ["https://example.com/a"], rows_match_source: false)
          Finish.call(audit: audit, user: user, verdict: verdict, note: note, sources: sources, rows_match_source: rows_match_source)
        end

        # Flags the list, then reopens the audit so its "before" snapshot holds the flag.
        def flag_and_restart
          Release.call(audit: @audit, user: @user, note: "restart", admin: false)
          @list.update!(items_need_revision: true)
          @audit = Start.call(user: @user, list: @list).data[:audit]
        end

        def pending_request(status)
          ::Books::BookSubmission.create!(
            user: @user, origin: :admin, input_method: :title_authors, typed_title: "Requested",
            typed_author_names: ["Y"], status: status, list: @list
          )
        end

        def marked!
          @list.update_columns(status: ::List.statuses[:unapproved], activate_after_audit: true)
        end

        test "finishes with after snapshot, diff and cleared lease" do
          @list.update!(name: "Renamed")
          result = finish
          audit = result.data[:audit].reload
          assert result.success?
          assert audit.finished?
          assert audit.verified?
          assert_nil audit.lease_expires_at
          assert_equal({"from" => @audit.before["fields"]["name"], "to" => "Renamed"}, audit.field_changes["fields"]["name"])
        end

        test "finish records open admin requests for the list" do
          stuck = books_book_submissions(:admin_needs_details)
          done = books_book_submissions(:admin_added)
          reader = books_book_submissions(:queued_goodreads)
          mine = ::Books::BookSubmission.create!(
            user: @user, origin: :admin, input_method: :title_authors, typed_title: "In flight",
            typed_author_names: ["Y"], status: :looking_up, list: @list
          )
          elsewhere = ::Books::BookSubmission.create!(
            user: @user, origin: :admin, input_method: :title_authors, typed_title: "Elsewhere",
            typed_author_names: ["X"], status: :queued, list: lists(:books_list)
          )
          [stuck, done, reader].each { |s| s.update_columns(list_id: @list.id) }

          audit = finish.data[:audit].reload
          assert_equal [mine.id], audit.field_changes["pending_submissions"]
          assert_not_includes audit.field_changes["pending_submissions"], elsewhere.id
          assert_not_includes audit.field_changes["pending_submissions"], stuck.id
        end

        test "a verified finish that leaves the rows complete activates a marked unapproved list" do
          marked!
          result = finish(rows_match_source: false)
          assert result.data[:activated]
          @list.reload
          assert @list.active?
          refute @list.activate_after_audit
        end

        test "a verified finish with rows_match_source activates a marked, flagged list" do
          marked!
          flag_and_restart
          result = finish(rows_match_source: true)
          assert result.data[:activated]
          assert @list.reload.active?
        end

        test "unverifiable does not activate" do
          marked!
          result = finish(verdict: "unverifiable", sources: [])
          refute result.data[:activated]
          @list.reload
          assert @list.unapproved?
          assert @list.activate_after_audit
        end

        test "rows still flagged do not activate" do
          marked!
          flag_and_restart
          result = finish
          refute result.data[:activated]
          assert @list.reload.unapproved?
          assert @list.activate_after_audit
        end

        test "a pending book request blocks activation even without rows_match_source" do
          marked!
          pending_request(:queued)
          result = finish
          assert result.success?
          refute result.data[:activated]
          assert @list.reload.unapproved?
          assert @list.activate_after_audit
        end

        test "a status Shane changed by hand is left alone" do
          marked!
          @list.update_columns(status: ::List.statuses[:approved])
          refute finish.data[:activated]
          assert @list.reload.approved?
          assert @list.activate_after_audit
        end

        test "a list Shane moved to approved and back to unapproved is not activated by a later finish" do
          marked!
          @list.update!(status: :approved)
          @list.update!(status: :unapproved)
          refute @list.reload.activate_after_audit
          refute finish.data[:activated]
          assert @list.reload.unapproved?
        end

        test "an unmarked unapproved list is never activated" do
          @list.update_columns(status: ::List.statuses[:unapproved])
          refute finish.data[:activated]
          assert @list.reload.unapproved?
        end

        test "an unverifiable audit needs no sources" do
          assert finish(verdict: "unverifiable", sources: []).success?
        end

        test "rows_match_source clears the flag and the audit records it" do
          flag_and_restart
          result = finish(rows_match_source: true)
          assert result.success?
          assert_not @list.reload.items_need_revision
          assert_equal({"from" => true, "to" => false}, result.data[:audit].reload.field_changes["fields"]["items_need_revision"])
        end

        test "rows_match_source with an unverifiable verdict is refused and changes nothing" do
          flag_and_restart
          result = finish(verdict: "unverifiable", sources: [], rows_match_source: true)
          assert_not result.success?
          assert_equal ["rows_match_source needs a verified verdict"], result.errors
          assert @list.reload.items_need_revision
          assert @audit.reload.in_progress?
        end

        test "rows_match_source is refused while a book request for the list is pending" do
          flag_and_restart
          request = pending_request(:looking_up)
          result = finish(rows_match_source: true)
          assert_not result.success?
          assert_equal ["rows_match_source cannot be used while book requests for this list are pending: #{request.id}"], result.errors
          assert @list.reload.items_need_revision
          assert @audit.reload.in_progress?
        end

        test "a needs_details request does not block rows_match_source" do
          flag_and_restart
          pending_request(:needs_details)
          assert finish(rows_match_source: true).success?
          assert_not @list.reload.items_need_revision
        end

        test "rows_match_source on an unflagged list is a no-op" do
          result = finish(rows_match_source: true)
          assert result.success?
          assert_not @list.reload.items_need_revision
          assert_not result.data[:audit].reload.field_changes["fields"].key?("items_need_revision")
        end

        test "without rows_match_source a flagged list stays flagged" do
          flag_and_restart
          assert finish.success?
          assert @list.reload.items_need_revision
        end

        test "a flag set during the audit can be cleared at finish" do
          @list.update!(items_need_revision: true)
          assert finish(rows_match_source: true).success?
          assert_not @list.reload.items_need_revision
        end

        test "finishing after the lease lapsed still works when nothing superseded it" do
          travel 4.hours do
            assert finish.success?
          end
        end

        test "finishing after another user's start replaced the audit conflicts" do
          travel 4.hours do
            Start.call(user: @other, list: @list)
            result = finish
            assert_not result.success?
            assert result.data[:conflict]
          end
        end

        test "another user cannot finish" do
          result = finish(user: @other)
          assert_not result.success?
          assert result.data[:conflict]
        end

        test "verified without sources is refused" do
          result = finish(sources: [])
          assert_not result.success?
          assert_not result.data[:conflict]
        end

        test "our own sites are refused as sources, including subdomains and archived copies" do
          [
            "https://thegreatestbooks.org/lists/122",
            "https://new.thegreatestbooks.org/lists/122",
            "http://www.thegreatestmusic.org/lists/9",
            "https://thegreatest.games/lists/3",
            "https://web.archive.org/web/2020/https://thegreatestbooks.org/lists/122"
          ].each do |url|
            result = finish(sources: ["https://example.com/a", url])
            assert_not result.success?, url
            assert_not result.data[:conflict]
            assert_match(/our own site/, result.errors.join)
          end
          assert @audit.reload.in_progress?
        end

        test "a source that only mentions our name in its path is allowed" do
          assert finish(sources: ["https://example.com/why-thegreatestbooks-is-wrong", "https://notthegreatestbooks.org/x"]).success?
        end

        test "non-URL sources, blank note and bad verdict are refused" do
          assert_not finish(sources: ["not a url"]).success?
          assert_not finish(sources: ["ftp://example.com/x"]).success?
          assert_not finish(sources: "https://example.com").success?
          assert_not finish(note: " ").success?
          assert_not finish(verdict: "maybe").success?
          assert @audit.reload.in_progress?
        end
        def claim_intake
          ::Books::List.unapproved.update_all(status: ::List.statuses[:approved])
          list = ::Books::List.create!(name: "Intake", status: :unapproved)
          token = ::Services::Lists::Intake::Queue.claim(user: @user).data[:lease_token]
          [list, list.list_audits.open.sole, token]
        end

        def intake_finish(audit, token, **opts)
          Finish.call(audit: audit, user: @user, verdict: "verified", note: "ok", sources: ["https://example.com/list"], rows_match_source: true, lease_token: token, **opts)
        end

        test "intake: a verified finish with every row activates the list on the main ranking and clears the lease" do
          list, audit, token = claim_intake
          r = intake_finish(audit, token)
          assert r.success?
          assert list.reload.active?
          assert RankedList.exists?(list: list, ranking_configuration: ranking_configurations(:books_global))
          assert_nil list.lease_token
          assert_equal ranking_configurations(:books_global).id, r.data[:ranking_configuration_id]
        end

        test "intake: ranking_configuration_id puts the list on that ranking instead" do
          list, audit, token = claim_intake
          other = ::Books::RankingConfiguration.create!(name: "Custom global", global: true, primary: false)
          assert intake_finish(audit, token, ranking_configuration_id: other.id).success?
          assert RankedList.exists?(list: list, ranking_configuration: other)
          refute RankedList.exists?(list: list, ranking_configuration: ranking_configurations(:books_global))
        end

        test "a claimed list with covered_year activates onto its year ranking without a ranking id" do
          list, audit, token = claim_intake
          list.update!(covered_year: 2025)
          year = ranking_configurations(:books_year_2025)
          ::Services::RankingConfigurations::RequestRefresh.stubs(:call)
          r = intake_finish(audit, token)
          assert r.success?
          assert list.reload.active?
          assert RankedList.exists?(list: list, ranking_configuration: year)
          refute RankedList.exists?(list: list, ranking_configuration: ranking_configurations(:books_global))
          assert_equal year.id, r.data[:ranking_configuration_id]
        end

        test "a ranking id that disagrees with covered_year is refused" do
          list, audit, token = claim_intake
          list.update!(covered_year: 2025)
          r = intake_finish(audit, token, ranking_configuration_id: ranking_configurations(:books_global).id)
          refute r.success?
          assert_includes r.errors.first, ranking_configurations(:books_year_2025).name
          assert audit.reload.in_progress?
          assert list.reload.unapproved?
          assert_equal token, list.lease_token
          assert_equal 0, RankedList.where(list: list).count
        end

        test "a ranking id naming a year ranking for a list without covered_year is refused" do
          list, audit, token = claim_intake
          r = intake_finish(audit, token, ranking_configuration_id: ranking_configurations(:books_year_2025).id)
          refute r.success?
          assert_includes r.errors.first, "covered_year"
          assert audit.reload.in_progress?
          assert list.reload.unapproved?
          assert_equal 0, RankedList.where(list: list).count
        end

        test "activation onto a year ranking requests that year's refresh" do
          list, audit, token = claim_intake
          list.update!(covered_year: 2025)
          ::Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: ranking_configurations(:books_year_2025)).once
          assert intake_finish(audit, token).success?
        end

        test "a create_admin_list list with covered_year activates onto its year ranking and requests its refresh" do
          marked!
          @audit.list.update!(covered_year: 2025)
          year = ranking_configurations(:books_year_2025)
          ::Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: year).once
          r = finish(rows_match_source: true)
          assert r.success?
          assert r.data[:activated]
          assert RankedList.exists?(list: @audit.list, ranking_configuration: year)
          assert_equal year.id, r.data[:ranking_configuration_id]
        end

        test "intake: a ranking already holding the list is not added twice" do
          list, audit, token = claim_intake
          RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global))
          assert intake_finish(audit, token).success?
          assert_equal 1, RankedList.where(list: list, ranking_configuration: ranking_configurations(:books_global)).count
        end

        test "intake: a finish that does not activate hands the list to a person" do
          list, audit, token = claim_intake
          assert intake_finish(audit, token, verdict: "unverifiable", rows_match_source: false).success?
          list.reload
          assert list.unapproved?
          assert list.needs_human_at
          assert_nil list.lease_token
          assert_equal 0, RankedList.where(list: list).count
        end

        test "intake: a missing or wrong lease token is a conflict and changes nothing" do
          list, audit, token = claim_intake
          [nil, "wrong"].each do |bad|
            r = intake_finish(audit, bad)
            refute r.success?
            assert r.data[:conflict]
          end
          assert audit.reload.in_progress?
          assert list.reload.unapproved?
          assert_equal token, list.lease_token
        end

        test "intake: an expired lease is a conflict" do
          _list, audit, token = claim_intake
          travel 3.hours + 1.minute do
            r = intake_finish(audit, token)
            refute r.success?
            assert r.data[:conflict]
          end
        end

        test "intake: a member's, archived or non-books ranking is refused before anything is written" do
          list, audit, token = claim_intake
          archived = ::Books::RankingConfiguration.create!(name: "Old", global: true, primary: false, archived: true)
          [ranking_configurations(:books_user), archived, ranking_configurations(:games_global)].each do |ranking|
            r = intake_finish(audit, token, ranking_configuration_id: ranking.id)
            refute r.success?
            assert audit.reload.in_progress?
            assert list.reload.unapproved?
            assert_equal token, list.lease_token
          end
        end

        test "ranking_configuration_id on a list that is not intake-held is refused" do
          r = Finish.call(audit: @audit, user: @user, verdict: "verified", note: "ok", sources: ["https://example.com/a"], ranking_configuration_id: ranking_configurations(:books_global).id)
          refute r.success?
          assert @audit.reload.in_progress?
        end

        test "a create_admin_list list still activates without a lease token" do
          marked!
          r = finish(rows_match_source: true)
          assert r.success?
          assert r.data[:activated]
          assert_nil r.data[:ranking_configuration_id]
        end

        test "intake: a verified finish without rows_match_source hands the list to a person" do
          list, audit, token = claim_intake
          assert intake_finish(audit, token, rows_match_source: false).success?
          list.reload
          assert list.unapproved?
          assert list.needs_human_at
          assert_equal 0, RankedList.where(list: list).count
        end

        test "intake: rows_match_source is refused while an admin book request is pending" do
          list, audit, token = claim_intake
          ::Books::BookSubmission.create!(
            user: @user, origin: :admin, input_method: :title_authors, typed_title: "Requested",
            typed_author_names: ["Y"], status: :queued, list: list
          )
          r = intake_finish(audit, token)
          refute r.success?
          refute r.data[:conflict]
          assert audit.reload.in_progress?
          assert list.reload.unapproved?
          assert_equal token, list.lease_token
        end

        test "intake: an explicit invalid ranking is refused even for an unverifiable finish" do
          list, audit, token = claim_intake
          r = intake_finish(audit, token, verdict: "unverifiable", rows_match_source: false, ranking_configuration_id: ranking_configurations(:books_user).id)
          refute r.success?
          assert audit.reload.in_progress?
          assert_equal token, list.reload.lease_token
        end

        test "intake: with no main ranking an activating finish is refused and nothing is written" do
          list, audit, token = claim_intake
          ::Books::RankingConfiguration.stubs(:default_primary).returns(nil)
          r = intake_finish(audit, token)
          refute r.success?
          assert_includes r.errors.first, "there is no main books ranking; pass ranking_configuration_id"
          assert audit.reload.in_progress?
          assert list.reload.unapproved?
          assert_equal token, list.lease_token
        end

        test "intake: with no main ranking an unverifiable hand-off still works" do
          list, audit, token = claim_intake
          ::Books::RankingConfiguration.stubs(:default_primary).returns(nil)
          assert intake_finish(audit, token, verdict: "unverifiable", rows_match_source: false).success?
          assert list.reload.needs_human_at
        end

        test "locks the list row before the audit row" do
          _list, audit, token = claim_intake
          locks = []
          sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            locks << payload[:sql][/FROM "(\w+)"/, 1] if payload[:sql].include?("FOR UPDATE")
          end
          intake_finish(audit, token)
          ActiveSupport::Notifications.unsubscribe(sub)
          assert_operator locks.index("lists"), :<, locks.index("list_audits")
        end
      end
    end
  end
end
