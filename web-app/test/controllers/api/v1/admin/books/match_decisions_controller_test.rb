require "test_helper"

module Api
  module V1
    module Admin
      module Books
        class MatchDecisionsControllerTest < ActionDispatch::IntegrationTest
          setup do
            host! "dev-new.thegreatestbooks.org"
            @low = match_decisions(:low_confidence_book_match)
            @sweep = match_decisions(:war_and_peace_sweep)
            @created = match_decisions(:new_book_created)
            @reviewed = match_decisions(:reviewed_book_match)
            @music = match_decisions(:dark_side_album_match)
          end

          def json = response.parsed_body.deep_symbolize_keys

          def list(params = {}, token: ApiTokenSecrets::ADMIN_READ)
            get "/api/v1/admin/match_decisions", params: params, headers: bearer(token)
          end

          def fetch(id, token: ApiTokenSecrets::ADMIN_READ)
            get "/api/v1/admin/match_decisions/#{id}", headers: bearer(token)
          end

          def ids = json[:data].map { |row| row[:id] }

          test "lists pending decisions by default, hides verify runs and conforms to the admin document" do
            list
            assert_api_response_conform(status: 200, api: :admin)

            assert_includes ids, @low.id
            assert_includes ids, @created.id
            assert_not_includes ids, @sweep.id
            assert_not_includes ids, @reviewed.id
            assert_not_includes ids, @music.id
          end

          test "newest first with id as the tiebreaker" do
            @low.update_columns(created_at: 3.days.ago)
            @created.update_columns(created_at: 1.day.ago)
            list
            assert_equal [@created.id, @low.id], ids & [@created.id, @low.id]
          end

          test "reviewed and verify filters" do
            list({reviewed: "reviewed"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [@reviewed.id], ids

            list({reviewed: "all", verify: "include"})
            assert_includes ids, @sweep.id
            assert_includes ids, @reviewed.id
            assert_includes ids, @low.id
            assert_not_includes ids, @music.id
          end

          test "entity, outcome, confidence and decided_by narrow the list" do
            author_decision = MatchDecision.create!(finder: "DataImporters::Books::Author::Finder", outcome: :unmatched,
              confidence: :low, decided_by: :fallback, needs_review: true, query: {}, candidates: [])

            list({entity: "author"})
            assert_equal [author_decision.id], ids

            list({entity: "book", outcome: "unmatched"})
            assert_equal [@created.id], ids

            list({confidence: "low", entity: "book"})
            assert_equal [@low.id, @created.id].sort, ids.sort

            list({decided_by: "fallback"})
            assert_equal [author_decision.id], ids
          end

          test "wikidata-link and viaf-link are entities" do
            link = MatchDecision.create!(finder: "Services::Books::Authors::ResolveWikidata", outcome: :matched,
              confidence: :low, decided_by: :rule, needs_review: true, query: {}, candidates: [])

            list({entity: "wikidata-link"})
            assert_equal [link.id], ids

            list({entity: "viaf-link"})
            assert_empty ids
          end

          test "subject_id finds one author's link decisions, also once reviewed" do
            tolstoy = books_authors(:tolstoy)
            make = ->(author) {
              MatchDecision.create!(finder: "Services::Books::Authors::ResolveWikidata", subject: author, outcome: :matched,
                confidence: :low, decided_by: :ai, needs_review: true)
            }
            mine = make.call(tolstoy)
            other = make.call(books_authors(:king))
            mine.review!(by: users(:admin_user))

            list({subject_id: tolstoy.id, entity: "wikidata-link", reviewed: "all"})
            assert_api_response_conform(status: 200, api: :admin)
            assert_equal [mine.id], ids
            assert_not_includes ids, other.id
          end

          test "subject_id that is not a positive integer is a 400" do
            ["x", "0", "-3", "1.5"].each do |value|
              list({subject_id: value})
              assert_api_response_conform(status: 400, api: :admin)
            end
          end

          test "the next page link keeps subject_id" do
            tolstoy = books_authors(:tolstoy)
            2.times do
              MatchDecision.create!(finder: "Services::Books::Authors::ResolveWikidata", subject: tolstoy, outcome: :matched,
                confidence: :low, decided_by: :ai, needs_review: true)
            end

            list({subject_id: tolstoy.id, entity: "wikidata-link", per_page: 1})
            assert_includes json[:links][:next], "subject_id=#{tolstoy.id}"
          end

          test "a bad filter value is a 400" do
            {entity: "album", outcome: "maybe", confidence: "huge", decided_by: "magic", reviewed: "some", verify: "yes"}.each do |key, value|
              list({key => value})
              assert_api_response_conform(status: 400, api: :admin)
            end
          end

          test "a row has subject and record labels and the review block" do
            @sweep.update_columns(needs_review: true)
            @reviewed.update_columns(reviewed_via: MatchDecision.reviewed_via.fetch("api"), verdict: MatchDecision.verdicts.fetch("confirmed"))
            list({reviewed: "all", verify: "include"})

            low = json[:data].find { |row| row[:id] == @low.id }
            assert_equal "book", low[:entity]
            assert_equal @low.finder, low[:finder]
            assert_equal "matched", low[:outcome]
            assert_equal "low", low[:confidence]
            assert_equal "ai", low[:decided_by]
            assert_equal books_books(:war_and_peace).title, low[:record][:label]
            assert_equal [books_books(:war_and_peace).id, "Books::Book"], [low[:record][:id], low[:record][:type]]
            assert_nil low[:subject]
            assert_nil low[:review]

            sweep = json[:data].find { |row| row[:id] == @sweep.id }
            assert_equal books_books(:war_and_peace).id, sweep[:subject][:id]
            assert_nil sweep[:record]

            reviewed = json[:data].find { |row| row[:id] == @reviewed.id }
            assert_equal [users(:admin_user).email, "api", "Looks right.", "confirmed"],
              reviewed[:review].values_at(:reviewed_by, :reviewed_via, :note, :verdict)
            assert reviewed[:review][:reviewed_at].present?
          end

          test "get returns the query, candidates and a current summary for an existing record" do
            fetch(@low.id)
            assert_api_response_conform(status: 200, api: :admin)

            data = json[:data]
            assert_equal @low.id, data[:id]
            assert_equal "War & Peace", data[:query][:title]
            assert_equal 1, data[:selected_index]
            candidate = data[:candidates].first
            assert_equal "Books::Book", candidate[:record_type]
            assert_equal ["opensearch"], candidate[:sources]
            assert_equal books_books(:war_and_peace).title, candidate[:current][:title]
          end

          test "a list item subject has a null label and does not break list or get" do
            item = list_items(:basic_item)
            @low.update_columns(subject_type: "ListItem", subject_id: item.id)

            list
            assert_api_response_conform(status: 200, api: :admin)
            subject = json[:data].find { |row| row[:id] == @low.id }[:subject]
            assert_equal [item.id, "ListItem"], [subject[:id], subject[:type]]
            assert_nil subject[:label]

            fetch(@low.id)
            assert_api_response_conform(status: 200, api: :admin)
            assert_nil json[:data][:subject][:label]
          end

          test "a candidate whose record is gone has a null current" do
            @low.update!(candidates: @low.candidates.map { |c| c.merge("record_id" => 999_999_999) })
            fetch(@low.id)
            assert_api_response_conform(status: 200, api: :admin)
            assert_nil json[:data][:candidates].first[:current]
          end

          test "a candidate that is not one of our record types has a null current" do
            @low.update!(candidates: [{"record_type" => nil, "external_key" => "Q1", "external_source" => "wikidata", "sources" => [], "scores" => {}, "evidence" => {}}])
            fetch(@low.id)
            assert_api_response_conform(status: 200, api: :admin)
            assert_nil json[:data][:candidates].first[:current]
          end

          test "an unknown id and another domain's decision are 404" do
            fetch(999_999_999)
            assert_api_response_conform(status: 404, api: :admin)
            assert_includes json[:detail], "No match decision 999999999 in the books queue."

            fetch(@music.id)
            assert_api_response_conform(status: 404, api: :admin)
          end

          # ---- review and reject_link ------------------------------------------

          def review(id, body = {}, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/match_decisions/#{id}/review", params: body, as: :json, headers: bearer(token)
          end

          def reject_link(id, body = {}, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/match_decisions/#{id}/reject_link", params: body, as: :json, headers: bearer(token)
          end

          def link_decision(finder: "Services::Books::Authors::ResolveWikidata", outcome: :matched, key: "Q7243")
            MatchDecision.create!(
              finder: finder, subject: books_authors(:tolstoy), record: nil, outcome: outcome, confidence: :medium,
              decided_by: :ai, needs_review: true, query: {"name" => "Leo Tolstoy"},
              candidates: [{"record_type" => nil, "record_id" => nil, "external_source" => "wikidata", "external_key" => key,
                            "sources" => ["name_search"], "scores" => {}, "evidence" => {"external_title" => "Leo Tolstoy"}}],
              selected_index: (outcome == :matched) ? 1 : nil, reason: "Works match."
            )
          end

          test "review stamps who, when, how, the verdict and the note, and returns the detail row" do
            review(@low.id, {verdict: "confirmed", note: "Same book."})
            assert_api_response_conform(status: 200, api: :admin)

            @low.reload
            assert @low.reviewed_at.present?
            assert_equal users(:admin_user), @low.reviewed_by
            assert @low.verdict_confirmed?
            assert_equal "Same book.", @low.review_note
            assert @low.reviewed_via_api?
            assert_equal [@low.id, "confirmed", "api"], json[:data].then { |d| [d[:id], d[:review][:verdict], d[:review][:reviewed_via]] }
            assert json[:data].key?(:candidates)
          end

          test "review without a verdict or note is fine" do
            review(@low.id)
            assert_api_response_conform(status: 200, api: :admin)

            assert @low.reload.reviewed_at.present?
            assert_nil @low.verdict
          end

          test "reviewing an already reviewed decision is a 409 and changes nothing" do
            before = @reviewed.reload.attributes
            review(@reviewed.id, {note: "again"})
            assert_api_response_conform(status: 409, api: :admin)

            assert_equal before, @reviewed.reload.attributes
            assert_equal "Match decision #{@reviewed.id} is already reviewed: drop it and move on.", json[:detail]
          end

          test "a bad verdict or an overlong note is a 400" do
            review(@low.id, {verdict: "maybe"})
            assert_api_response_conform(status: 400, api: :admin)

            review(@low.id, {note: "x" * 1001})
            assert_api_response_conform(status: 400, api: :admin)
            assert_nil @low.reload.reviewed_at
          end

          test "rejecting a matched Wikidata decision by review points at reject_match_decision_link and changes nothing" do
            decision = link_decision
            review(decision.id, {verdict: "rejected"})
            assert_api_response_conform(status: 422, api: :admin)

            assert_includes json[:detail], "reject_match_decision_link"
            assert_nil decision.reload.reviewed_at
            assert_nil decision.verdict
          end

          test "rejecting an unmatched link decision, or an author finder decision, by review is allowed" do
            unmatched = link_decision(outcome: :unmatched)
            review(unmatched.id, {verdict: "rejected"})
            assert_api_response_conform(status: 200, api: :admin)
            assert unmatched.reload.verdict_rejected?

            author_decision = MatchDecision.create!(finder: "DataImporters::Books::Author::Finder", outcome: :matched,
              confidence: :low, decided_by: :ai, needs_review: true, record: books_authors(:tolstoy), query: {"name" => "x"},
              candidates: [{"record_type" => "Books::Author", "record_id" => books_authors(:tolstoy).id, "sources" => [], "scores" => {}, "evidence" => {}}],
              selected_index: 1)
            review(author_decision.id, {verdict: "rejected"})
            assert_api_response_conform(status: 200, api: :admin)
            assert author_decision.reload.verdict_rejected?
          end

          test "review of an unknown id is 404, of another domain's decision is 404, and needs the write scope" do
            review(999_999_999)
            assert_api_response_conform(status: 404, api: :admin)

            review(@music.id)
            assert_api_response_conform(status: 404, api: :admin)

            review(@low.id, {}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)
            assert_nil @low.reload.reviewed_at
          end

          test "review by a user without a books write role is a 403" do
            ::Books::BookPolicy.any_instance.stubs(:update?).returns(false)

            review(@low.id)
            assert_api_response_conform(status: 403, api: :admin)
            assert_equal "forbidden", json[:code]
            assert_nil @low.reload.reviewed_at
          end

          test "reject_link removes the identifier, rejects the decision with the note, and stamps the cascade via the API" do
            stub_workflow_dispatch
            author = books_authors(:tolstoy)
            author.identifiers.create!(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            decision = link_decision
            sibling = link_decision

            reject_link(decision.id, {note: "Wrong Tolstoy."})
            assert_api_response_conform(status: 200, api: :admin)

            assert_not author.identifiers.exists?(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            decision.reload
            assert decision.verdict_rejected?
            assert_equal "Link rejected. \u2014 Wrong Tolstoy.", decision.review_note
            assert_equal [decision.id, sibling.id].sort, json[:data][:rejected].sort
            assert_equal decision.id, json[:data][:decision][:id]
            assert_includes json[:data][:reverted], "wikidata_qid"
            assert_equal 0, json[:data][:descriptions_deprecated]

            sibling.reload
            assert sibling.verdict_rejected?
            assert sibling.reviewed_via_api?
            assert_equal users(:admin_user), sibling.reviewed_by
            assert_equal "Link rejected.", sibling.review_note
          end

          test "reject_link without a note leaves the service's note" do
            stub_workflow_dispatch
            decision = link_decision
            reject_link(decision.id)
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal "Link rejected.", decision.reload.review_note
            assert decision.reviewed_via_api?
          end

          test "reject_link refuses what the service refuses, with its message" do
            stub_workflow_dispatch
            unmatched = link_decision(outcome: :unmatched)
            reject_link(unmatched.id)
            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "Only a decision that matched a record can be rejected."

            reject_link(@low.id)
            assert_api_response_conform(status: 422, api: :admin)
            assert_includes json[:detail], "Only a Wikidata or VIAF link decision can be rejected."

            done = link_decision
            done.update!(verdict: :rejected)
            reject_link(done.id)
            assert_api_response_conform(status: 409, api: :admin)
            assert_equal "Match decision #{done.id} is already rejected, so there is nothing left to undo: move on.", json[:detail]
          end

          def restore_link(id, body = {}, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/match_decisions/#{id}/restore_link", params: body, as: :json, headers: bearer(token)
          end

          def rejected_link_decision
            stub_workflow_dispatch
            author = books_authors(:tolstoy)
            author.identifiers.create!(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            decision = link_decision
            assert ::Services::Books::Authors::RejectExternalLink.call(decision: decision, user: users(:admin_user)).success?
            decision.reload
          end

          test "restore_link restores a rejected link and returns the identifier" do
            decision = rejected_link_decision
            assert_not books_authors(:tolstoy).identifiers.exists?(identifier_type: "books_author_wikidata_qid", value: "Q7243")

            restore_link(decision.id)
            assert_api_response_conform(status: 200, api: :admin)

            assert books_authors(:tolstoy).identifiers.exists?(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            assert decision.reload.verdict_confirmed?
            assert_includes json[:data][:restored], decision.id
            assert_equal decision.id, json[:data][:decision][:id]
            assert_equal "Q7243", json[:data][:identifier][:value]
          end

          test "restore_link appends the note to the review note" do
            decision = rejected_link_decision
            restore_link(decision.id, {note: "Checked: it is him."})
            assert_api_response_conform(status: 200, api: :admin)

            assert decision.reload.review_note.end_with?(" \u2014 Checked: it is him.")
          end

          test "restore_link is 409 for a decision that is not rejected" do
            stub_workflow_dispatch
            decision = link_decision
            restore_link(decision.id)
            assert_api_response_conform(status: 409, api: :admin)
            assert_nil decision.reload.verdict
          end

          test "restore_link is 422 when the author holds another id of that type, with the detail" do
            decision = rejected_link_decision
            books_authors(:tolstoy).identifiers.create!(identifier_type: "books_author_wikidata_qid", value: "Q999")

            restore_link(decision.id)
            assert_api_response_conform(status: 422, api: :admin)
            assert json[:detail].present?
            assert decision.reload.verdict_rejected?
          end

          test "restore_link is 422 for a decision that is not a link decision" do
            restore_link(@low.id)
            assert_api_response_conform(status: 422, api: :admin)
          end

          test "restore_link needs the merge scope and a books delete role" do
            decision = rejected_link_decision
            restore_link(decision.id, {}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            ::Books::AuthorPolicy.any_instance.stubs(:destroy?).returns(false)
            restore_link(decision.id)
            assert_api_response_conform(status: 403, api: :admin)
            assert_equal "forbidden", json[:code]
            assert decision.reload.verdict_rejected?
          end

          test "restore_link is 404 outside the books queue" do
            restore_link(@music.id)
            assert_api_response_conform(status: 404, api: :admin)
          end

          test "reject_link needs the merge scope and a books delete role, and a bad note is a 400" do
            decision = link_decision
            reject_link(decision.id, {}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            ::Books::AuthorPolicy.any_instance.stubs(:destroy?).returns(false)
            reject_link(decision.id)
            assert_api_response_conform(status: 403, api: :admin)
            assert_equal "forbidden", json[:code]
            assert_nil decision.reload.verdict

            ::Books::AuthorPolicy.any_instance.unstub(:destroy?)
            reject_link(decision.id, {note: "x" * 1001})
            assert_api_response_conform(status: 400, api: :admin)
            assert_nil decision.reload.verdict
          end

          test "reject_link on a decision whose author is gone is a 422 with the service's message" do
            stub_workflow_dispatch
            decision = link_decision
            decision.update_columns(subject_id: 999_999_999)
            reject_link(decision.id)
            assert_api_response_conform(status: 422, api: :admin)

            assert_includes json[:detail], "The author is gone."
            assert_nil decision.reload.verdict
          end

          test "rejecting a matched VIAF decision by review is a 422 pointing at reject_match_decision_link" do
            decision = link_decision(finder: "Services::Books::Authors::ResolveViaf", key: "96987389")
            review(decision.id, {verdict: "rejected"})
            assert_api_response_conform(status: 422, api: :admin)

            assert_includes json[:detail], "reject_match_decision_link"
            assert_nil decision.reload.reviewed_at
          end

          test "reject_link of an unknown id is 404" do
            reject_link(999_999_999)
            assert_api_response_conform(status: 404, api: :admin)
          end

          # ---- claim, skip and the lease on writes ------------------------------

          def claim(body = {}, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/match_decisions/claims", params: body, as: :json, headers: bearer(token)
          end

          def skip(id, body = {}, token: ApiTokenSecrets::ADMIN)
            post "/api/v1/admin/match_decisions/#{id}/skip", params: body, as: :json, headers: bearer(token)
          end

          # Leaves only what a test creates in the queue.
          def clear_queue
            MatchDecision.update_all(needs_review: false)
            [@low, @created].each(&:reload)
          end

          def hold(decision, token: "tok", until_time: 10.minutes.from_now)
            decision.update!(lease_token: token, lease_expires_at: until_time)
            decision
          end

          def count_queries
            count = 0
            counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
            ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
            count
          end

          test "claim leases decisions and conforms" do
            clear_queue
            @low.update!(needs_review: true)

            claim
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [@low.id], ids
            assert_equal [:lease_expires_at, :lease_token, :remaining], json[:meta].keys.sort
            assert json[:meta][:lease_token].present?
            assert_equal json[:meta][:lease_token], @low.reload.lease_token
            assert_equal [nil, nil], json[:data].first.values_at(:needs_human_at, :needs_human_reason)

            claim
            assert_api_response_conform(status: 200, api: :admin)
            assert_empty json[:data]
            assert_nil json[:meta][:lease_token]
            assert_equal 0, json[:meta][:remaining]
          end

          test "claim takes an entity" do
            clear_queue
            @low.update!(needs_review: true)
            author_decision = link_decision.tap { |decision| decision.update!(needs_review: true) }

            claim({entity: "wikidata-link"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal [author_decision.id], ids
            assert_nil @low.reload.lease_token
          end

          test "claim refuses a bad limit and an unknown entity with a 400" do
            [{limit: 0}, {limit: 26}, {limit: "5"}, {entity: "album"}].each do |body|
              claim(body)
              assert_api_response_conform(status: 400, api: :admin)
            end
            assert_nil @low.reload.lease_token
          end

          test "claim needs the write scope and a books write role" do
            claim({}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            ::Books::BookPolicy.any_instance.stubs(:update?).returns(false)
            claim
            assert_api_response_conform(status: 403, api: :admin)
            assert_nil @low.reload.lease_token
          end

          test "claim costs the same queries for 2 decisions as for 8" do
            clear_queue
            books = ::Books::Book.order(:id).to_a
            authors = ::Books::Author.order(:id).to_a
            # Distinct records, so a missing preload shows as extra queries rather than cache hits.
            8.times do |index|
              MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", outcome: :matched, confidence: :low,
                decided_by: :ai, needs_review: true, record: books[index % books.size],
                subject: authors[index % authors.size], created_at: (10 - index).minutes.ago)
            end

            claim({limit: 1}) # the first claim loads what later ones reuse
            MatchDecision.update_all(lease_token: nil, lease_expires_at: nil)
            few = count_queries { claim({limit: 2}) }
            assert_equal 2, ids.size
            MatchDecision.update_all(lease_token: nil, lease_expires_at: nil)
            many = count_queries { claim({limit: 8}) }
            assert_equal 8, ids.size

            assert_equal few, many
          end

          test "skip hands the decision over" do
            hold(@low)
            skip(@low.id, {reason: "Two Tolstoys, no way to tell.", lease_token: "tok"})
            assert_api_response_conform(status: 200, api: :admin)

            assert_equal "Two Tolstoys, no way to tell.", json[:data][:needs_human_reason]
            assert_nil @low.reload.lease_token
            assert_nil @low.reviewed_at

            list({reviewed: "needs_human"})
            assert_equal [@low.id], ids
            assert_equal "Two Tolstoys, no way to tell.", json[:data].first[:needs_human_reason]
            list
            assert_not_includes ids, @low.id
          end

          test "skip refuses what the service refuses" do
            skip(@low.id, {reason: " "})
            assert_api_response_conform(status: 422, api: :admin)

            skip(@low.id, {reason: 5})
            assert_api_response_conform(status: 400, api: :admin)

            skip(@low.id, {})
            assert_api_response_conform(status: 400, api: :admin)

            skip(@low.id, {reason: "x", lease_token: 5})
            assert_api_response_conform(status: 400, api: :admin)

            skip(@reviewed.id, {reason: "x"})
            assert_api_response_conform(status: 409, api: :admin)
            assert_equal "only an open item can be skipped; this one is closed or already waits for a person: drop it and move on", json[:detail]

            hold(@low)
            skip(@low.id, {reason: "x", lease_token: "other"})
            assert_api_response_conform(status: 409, api: :admin)
            assert_nil @low.reload.needs_human_at
          end

          test "skip of an unknown id or another domain's decision is 404, and needs the write scope and a books write role" do
            skip(999_999_999, {reason: "x"})
            assert_api_response_conform(status: 404, api: :admin)

            skip(@music.id, {reason: "x"})
            assert_api_response_conform(status: 404, api: :admin)

            skip(@low.id, {reason: "x"}, token: ApiTokenSecrets::ADMIN_READ)
            assert_api_response_conform(status: 403, api: :admin)

            ::Books::BookPolicy.any_instance.stubs(:update?).returns(false)
            skip(@low.id, {reason: "x"})
            assert_api_response_conform(status: 403, api: :admin)
            assert_nil @low.reload.needs_human_at
          end

          test "review needs the token of a decision someone holds" do
            hold(@low)

            review(@low.id)
            assert_api_response_conform(status: 409, api: :admin)
            assert_includes json[:detail], "holds this item until"

            review(@low.id, {lease_token: "wrong"})
            assert_api_response_conform(status: 409, api: :admin)
            assert_includes json[:detail], "no longer yours"
            assert_nil @low.reload.reviewed_at

            review(@low.id, {lease_token: "tok"})
            assert_api_response_conform(status: 200, api: :admin)
            assert @low.reload.reviewed_at.present?
          end

          test "review without a token works on a decision nobody holds, and on one whose lease has lapsed" do
            review(@low.id)
            assert_api_response_conform(status: 200, api: :admin)

            hold(@created, until_time: 1.minute.ago)
            review(@created.id)
            assert_api_response_conform(status: 200, api: :admin)
          end

          test "review with a lapsed token works until another claim replaced it" do
            hold(@low, until_time: 1.minute.ago)
            review(@low.id, {lease_token: "tok"})
            assert_api_response_conform(status: 200, api: :admin)

            hold(@created, until_time: 1.minute.ago)
            @created.update!(lease_token: "newer", lease_expires_at: 10.minutes.from_now)
            review(@created.id, {lease_token: "tok"})
            assert_api_response_conform(status: 409, api: :admin)
            assert_nil @created.reload.reviewed_at
          end

          test "reject_link on a decision another agent holds removes nothing" do
            stub_workflow_dispatch
            author = books_authors(:tolstoy)
            author.identifiers.create!(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            decision = hold(link_decision)

            [{lease_token: "stale"}, {}].each do |body|
              reject_link(decision.id, body)
              assert_api_response_conform(status: 409, api: :admin)
            end

            assert author.identifiers.exists?(identifier_type: "books_author_wikidata_qid", value: "Q7243")
            assert_nil decision.reload.verdict
          end

          test "reject_link still works on a confirmed link and on one never flagged" do
            stub_workflow_dispatch
            confirmed = link_decision
            confirmed.update!(reviewed_at: Time.current, reviewed_by: users(:admin_user), verdict: :confirmed)
            reject_link(confirmed.id)
            assert_api_response_conform(status: 200, api: :admin)

            never_flagged = link_decision
            never_flagged.update!(needs_review: false)
            reject_link(never_flagged.id)
            assert_api_response_conform(status: 200, api: :admin)
          end

          test "a decision a third agent gave up on can still be reviewed by its late holder, and by no one else" do
            clear_queue
            hold(@low, token: "old", until_time: 1.minute.ago)
            @low.update_columns(claims: 3, needs_review: true)

            claim
            assert_api_response_conform(status: 200, api: :admin)
            assert_empty json[:data]
            assert_predicate @low.reload, :needs_person?
            assert_equal "old", @low.lease_token

            review(@low.id, {lease_token: "wrong"})
            assert_api_response_conform(status: 409, api: :admin)
            assert_nil @low.reload.reviewed_at

            review(@low.id, {lease_token: "old"})
            assert_api_response_conform(status: 200, api: :admin)
            assert @low.reload.reviewed_at.present?
          end

          test "reject_link is serialised with a review: a decision found rejected once locked is a 409" do
            stub_workflow_dispatch
            decision = link_decision
            # Another request rejects the row after this one read it and before it locks it.
            ::Books::AuthorPolicy.any_instance.stubs(:destroy?).with do
              MatchDecision.where(id: decision.id).update_all(verdict: MatchDecision.verdicts[:rejected])
              true
            end.returns(true)
            reject_link(decision.id)
            assert_api_response_conform(status: 409, api: :admin)
          end

          test "reject_link with the holder's token works" do
            stub_workflow_dispatch
            decision = hold(link_decision)

            reject_link(decision.id, {lease_token: "tok"})
            assert_api_response_conform(status: 200, api: :admin)
            assert decision.reload.verdict_rejected?
          end

          test "a read token works and a non-admin token is 403" do
            list(token: ApiTokenSecrets::ADMIN_READ)
            assert_response :success

            list(token: ApiTokenSecrets::MEMBER)
            assert_api_response_conform(status: 403, api: :admin)
          end
        end
      end
    end
  end
end
