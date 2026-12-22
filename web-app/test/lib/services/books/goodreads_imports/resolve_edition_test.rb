# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module GoodreadsImports
      class ResolveEditionTest < ActiveSupport::TestCase
        include GoodreadsImportHelper

        setup do
          stub_resolution_services
          @import = ::Books::GoodreadsImport.create!(user: users(:editor_user), status: :resolving)
          @war_and_peace = books_books(:war_and_peace)
        end

        test "an exact title and author match links the existing book, unflagged" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869)

          result = ResolveEdition.call(edition: edition, import: @import)

          edition.reload
          decision = edition.match_decision
          assert_equal [:matched, @war_and_peace], [result.data[:outcome], edition.book]
          assert_equal [true, true], [edition.matched?, edition.verification_not_needed?]
          assert_equal ["high", false, edition], [decision.confidence, decision.needs_review, decision.subject]
        end

        test "an ISBN the catalog holds links its book with certainty" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", isbn13: "9780140447934")

          ResolveEdition.call(edition: edition, import: @import)

          assert_equal [@war_and_peace, "certain"], [edition.reload.book, edition.match_decision.confidence]
        end

        test "nothing found and no page yet: the edition waits for Goodreads, unflagged, and asks for nothing yet" do
          edition = goodreads_edition(lookup_requested_at: 1.day.ago, lookup_after: 1.hour.ago)
          ::Books::Goodreads::FetchPageJob.expects(:perform_async).never
          ::Books::Goodreads::FetchPageJob.expects(:request).never

          result = ResolveEdition.call(edition: edition, import: @import)

          edition.reload
          assert_equal :pending, result.data[:outcome]
          assert_equal [true, @import, nil], [edition.verification_pending?, edition.pending_import, edition.book]
          assert_equal false, edition.match_decision.needs_review
          assert_equal [nil, nil], [edition.lookup_requested_at, edition.lookup_after]
        end

        test "nothing found with its page cached creates a provisional, verified book at once" do
          edition = goodreads_edition
          goodreads_page(goodreads_book_id: edition.goodreads_book_id)
          ::Books::Goodreads::FetchPageJob.expects(:perform_async).never

          result = ResolveEdition.call(edition: edition, import: @import)

          edition.reload
          assert_equal :created, result.data[:outcome]
          assert_equal [true, true], [edition.book.provisional?, edition.verification_verified?]
        end

        test "nothing found with a not-found page cached parks the edition" do
          edition = goodreads_edition
          goodreads_page(goodreads_book_id: edition.goodreads_book_id, outcome: :not_found)

          assert_no_difference("::Books::Book.count") do
            assert_equal :parked, ResolveEdition.call(edition: edition, import: @import).data[:outcome]
          end
        end

        test "nothing found with only a page copied from the old site: nothing is created and the edition waits for Goodreads" do
          edition = goodreads_edition
          goodreads_page(goodreads_book_id: edition.goodreads_book_id, source: :legacy)

          assert_no_difference(["::Books::Book.count", "::Books::Author.count"]) do
            assert_equal :pending, ResolveEdition.call(edition: edition, import: @import).data[:outcome]
          end
          assert_predicate edition.reload, :verification_pending?
        end

        test "a waiting edition is not resolved again" do
          edition = goodreads_edition(verification: :pending)
          finder = mock("finder")
          finder.expects(:call).never

          assert_equal :pending, ResolveEdition.call(edition: edition, import: @import, finder: finder).data[:outcome]
        end

        test "a rolled-back resolution queues no fetch" do
          edition = goodreads_edition
          ::Books::Goodreads::FetchPageJob.expects(:perform_async).never

          ActiveRecord::Base.transaction(requires_new: true) do
            ResolveEdition.call(edition: edition, import: @import)
            raise ActiveRecord::Rollback
          end

          assert edition.reload.verification_not_needed?
        end

        test "an edition another import sent to Goodreads while this one ran the finder keeps that import's decision" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 0)
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")
          other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :resolving)
          other_decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition,
            outcome: :unmatched, confidence: :high, decided_by: :rule)
          real = ::DataImporters::Books::Book::Finder.new
          racing = Object.new
          racing.define_singleton_method(:call) do |**options|
            real.call(**options).tap do
              ::Books::GoodreadsEdition.where(id: edition.id).update_all(verification: 1, match_decision_id: other_decision.id,
                pending_import_id: other_import.id)
            end
          end
          ::Books::Goodreads::FetchPageJob.expects(:perform_async).never

          result = ResolveEdition.call(edition: edition, import: @import, finder: racing)

          edition.reload
          assert_equal :pending, result.data[:outcome]
          assert_equal [other_decision, other_import], [edition.match_decision, edition.pending_import]
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
        end

        # An import's run loads its editions when its slice starts; another
        # import may send one to wait before the run reaches it.
        def sent_to_wait_meanwhile(edition, other_import)
          decision = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition,
            outcome: :unmatched, confidence: :high, decided_by: :rule)
          ::Books::GoodreadsEdition.where(id: edition.id).update_all(
            verification: ::Books::GoodreadsEdition.verifications[:pending], match_decision_id: decision.id,
            pending_import_id: other_import.id, lookup_requested_at: 2.hours.ago, lookup_after: 1.hour.from_now
          )
        end

        test "a match for an edition another import sent to wait ends the wait, though this copy never saw it" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869)
          other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          sent_to_wait_meanwhile(edition, other_import)

          result = ResolveEdition.call(edition: edition, import: @import)

          fresh = ::Books::GoodreadsEdition.find(edition.id)
          assert_equal [:matched, @war_and_peace], [result.data[:outcome], fresh.book]
          assert_equal [true, nil, nil, nil], [fresh.verification_not_needed?, fresh.pending_import_id, fresh.lookup_requested_at, fresh.lookup_after]
          assert_equal fresh.match_decision, edition.match_decision
        end

        test "the import that waited on that edition is woken when the match ends the wait" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869)
          other_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :verifying)
          other_import.rows.create!(row_number: 1, goodreads_edition: edition)
          sent_to_wait_meanwhile(edition, other_import)
          ::Books::Goodreads::RunImportJob.expects(:push).with(other_import.id, run_number: other_import.run_number)

          ResolveEdition.call(edition: edition, import: @import)
        end

        test "a match for an edition another import settled meanwhile leaves that import's answer alone" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869)
          other = ::Books::Book.create!(title: "War and Peace", provisional: true)
          ::Books::GoodreadsEdition.where(id: edition.id).update_all(book_id: other.id, resolution: 1, resolved_at: Time.current)

          result = ResolveEdition.call(edition: edition, import: @import)

          fresh = ::Books::GoodreadsEdition.find(edition.id)
          assert_equal [:cached, other, "created"], [result.data[:outcome], fresh.book, fresh.resolution]
        end

        test "a confident AI 'none of these' creates a book unflagged; it never takes the top search hit" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 0)
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")
          goodreads_page(goodreads_book_id: edition.goodreads_book_id, title: "War and Peace in the Garden",
            authors: [["Leo Tolstoy", "Author"]])

          result = ResolveEdition.call(edition: edition, import: @import)

          edition.reload
          assert_equal :created, result.data[:outcome]
          assert_not_equal @war_and_peace, edition.book
          assert edition.book.provisional?
          refute edition.match_decision.needs_review
        end

        test "a medium-confidence AI 'none of these' creates a book and stays flagged" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 0, confidence: "medium")
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")
          goodreads_page(goodreads_book_id: edition.goodreads_book_id, title: "War and Peace in the Garden",
            authors: [["Leo Tolstoy", "Author"]])

          result = ResolveEdition.call(edition: edition, import: @import)

          edition.reload
          assert_equal :created, result.data[:outcome]
          assert_not_equal @war_and_peace, edition.book
          assert edition.book.provisional?
          assert edition.match_decision.needs_review
        end

        test "a medium-confidence AI match links the book and flags it" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 1, confidence: "medium")
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")

          assert_no_difference("::Books::Book.count") { ResolveEdition.call(edition: edition, import: @import) }

          assert_equal [@war_and_peace, true], [edition.reload.book, edition.match_decision.needs_review]
        end

        test "an AI failure creates nothing: the edition waits for the next run and its decision leaves the review queue" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          task = stub("select_candidate_task")
          task.stubs(:call).raises(RuntimeError, "OpenAI 429")
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).returns(task)
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")

          assert_no_difference("::Books::Book.count") do
            assert_raises(ResolveEdition::MatchingFailed) { ResolveEdition.call(edition: edition, import: @import) }
          end

          assert_nil edition.reload.resolved_at
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
          assert_equal 1, @import.reload.ai_calls_count
        end

        test "a failed creation, retried, leaves only the decision that was used in the review queue" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 0, confidence: "medium")
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")
          goodreads_page(goodreads_book_id: edition.goodreads_book_id, title: "War and Peace in the Garden",
            authors: [["Leo Tolstoy", "Author"]])
          failing = Object.new
          def failing.call(**)
            ::DataImporters::ImportResult.new(item: ::Books::Book.new, provider_results: [], success: false)
          end
          assert_raises(CreateBook::CreateFailed) { ResolveEdition.call(edition: edition, import: @import, importer: failing) }

          ResolveEdition.call(edition: edition.reload, import: @import)

          assert_equal [edition.reload.match_decision], ::MatchDecision.needing_review.where(subject: edition).to_a
        end

        test "an edition another import resolved while this one waited leaves this import's decision out of the review queue" do
          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 0)
          edition = goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy")
          other = ::Books::Book.create!(title: "War and Peace in the Garden", provisional: true)
          real = ::DataImporters::Books::Book::Finder.new
          racing = Object.new
          racing.define_singleton_method(:call) do |**options|
            real.call(**options).tap do
              ::Books::GoodreadsEdition.where(id: edition.id).update_all(book_id: other.id, resolution: 1, resolved_at: Time.current)
            end
          end

          result = ResolveEdition.call(edition: edition, import: @import, finder: racing)

          assert_equal :cached, result.data[:outcome]
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
        end

        test "a flagged decision orphaned by a crashed earlier run leaves the review queue once the edition resolves" do
          edition = goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy", original_publication_year: 1869)
          orphan = ::MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", subject: edition, outcome: :unmatched,
            confidence: :low, decided_by: :ai, needs_review: true)

          ResolveEdition.call(edition: edition, import: @import)

          assert_not orphan.reload.needs_review
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
        end

        test "AI calls are counted on the import; rule decisions are not" do
          ResolveEdition.call(edition: goodreads_edition(title: "War and Peace", primary_author: "Leo Tolstoy",
            original_publication_year: 1869), import: @import)
          assert_equal 0, @import.reload.ai_calls_count

          ::Search::Books::Search::BookByTitleAndAuthors.stubs(:call).returns([search_hit(@war_and_peace)])
          stub_matching_ai(selected_index: 1, confidence: "medium")
          ResolveEdition.call(edition: goodreads_edition(title: "War and Peace in the Garden", primary_author: "Leo Tolstoy"),
            import: @import)

          assert_equal 1, @import.reload.ai_calls_count
        end

        test "the import's AI call count rises by the calls the finder made" do
          finder = mock("finder")
          match = ::DataImporters::Match.new(outcome: :unmatched, confidence: :high, decided_by: :rule, ai_calls: 2,
            decision: nil)
          finder.stubs(:call).returns(match)
          edition = goodreads_edition(title: "Guerra e pace", primary_author: "Leo Tolstoy")

          ResolveEdition.call(edition: edition, import: @import, finder: finder)

          assert_equal 2, @import.reload.ai_calls_count
        end

        test "a translation the author list names is linked to the book we hold, and counts its one AI call" do
          Rails.application.config.x.author_duplicates.stubs(:import_check_enabled).returns(true)
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).returns(
            ::Services::Books::AuthorDuplicates::IncomingBook::Result.new(success?: true, errors: [], data: {
              asked: true, book: @war_and_peace, confidence: "high", reason: "Italian title of the novel.", ai_chat: ai_chats(:general_chat)
            })
          )
          edition = goodreads_edition(title: "Guerra e pace", primary_author: "Leo Tolstoy")

          assert_no_difference("::Books::Book.count") do
            ResolveEdition.call(edition: edition, import: @import)
          end

          assert_equal [@war_and_peace, "high", false], [edition.reload.book, edition.match_decision.confidence, edition.match_decision.needs_review]
          assert_equal 1, @import.reload.ai_calls_count
        end

        test "an author list call that raises is a failed match too: it counts its call and leaves nothing to review" do
          Rails.application.config.x.author_duplicates.stubs(:import_check_enabled).returns(true)
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).raises(RuntimeError, "OpenAI 429")
          edition = goodreads_edition(title: "Guerra e pace", primary_author: "Leo Tolstoy")

          assert_no_difference("::Books::Book.count") do
            assert_raises(ResolveEdition::MatchingFailed) { ResolveEdition.call(edition: edition, import: @import) }
          end

          assert_equal 1, @import.reload.ai_calls_count
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
          assert_nil edition.reload.resolved_at
        end

        test "a failed author list call is a failed match: it raises, counts its call and leaves nothing to review" do
          Rails.application.config.x.author_duplicates.stubs(:import_check_enabled).returns(true)
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).returns(
            ::Services::Books::AuthorDuplicates::IncomingBook::Result.new(success?: false, errors: ["boom"], data: {asked: true})
          )
          edition = goodreads_edition(title: "Guerra e pace", primary_author: "Leo Tolstoy")

          assert_no_difference("::Books::Book.count") do
            assert_raises(ResolveEdition::MatchingFailed) { ResolveEdition.call(edition: edition, import: @import) }
          end

          assert_equal 1, @import.reload.ai_calls_count
          assert_equal 0, ::MatchDecision.needing_review.where(subject: edition).count
          assert_nil edition.reload.resolved_at
        end

        test "an edition already resolved is reused without asking the finder" do
          edition = goodreads_edition(book: @war_and_peace, resolution: :matched, resolved_at: Time.current)
          finder = mock("finder")
          finder.expects(:call).never

          result = ResolveEdition.call(edition: edition, import: @import, finder: finder)

          assert_equal :cached, result.data[:outcome]
        end

        test "an edition whose book was deleted is resolved again" do
          gone = ::Books::Book.create!(title: "The Quiet Year")
          edition = goodreads_edition(book: gone, resolution: :matched, resolved_at: 1.day.ago)
          goodreads_page(goodreads_book_id: edition.goodreads_book_id)
          gone.destroy!

          result = ResolveEdition.call(edition: edition.reload, import: @import)

          assert_equal :created, result.data[:outcome]
          assert edition.reload.book.present?
        end

        test "a later import finds the provisional book an earlier one created instead of making another" do
          first = goodreads_edition(goodreads_book_id: 90_000_001)
          goodreads_page(goodreads_book_id: 90_000_001)
          ResolveEdition.call(edition: first, import: @import)
          later_import = ::Books::GoodreadsImport.create!(user: users(:regular_user), status: :resolving)
          second = goodreads_edition(goodreads_book_id: 90_000_002)

          assert_no_difference("::Books::Book.count") { ResolveEdition.call(edition: second, import: later_import) }

          assert_equal first.reload.book, second.reload.book
          assert_equal "matched", second.match_decision.outcome
        end
      end
    end
  end
end
