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
      end
    end
  end
end
