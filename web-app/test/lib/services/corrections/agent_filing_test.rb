require "test_helper"

module Services
  module Corrections
    class AgentFilingTest < ActiveSupport::TestCase
      NOTES = "The subtitle on this book is wrong according to the publisher."
      URL = "https://example.com/a"

      setup do
        @book = books_books(:crime_and_punishment)
        @user = users(:regular_user)
        ::Correction.where(correctable: @book).destroy_all
      end

      def file(notes: NOTES, sources: [URL], queue: "book_facts", book: @book)
        AgentFiling.call(book: book, notes: notes, sources: sources, queue: queue, user: @user)
      end

      test "creates a pending agent correction" do
        result = file
        correction = result.data[:correction]

        assert_predicate result, :success?
        refute result.data[:appended]
        assert_predicate correction, :agent?
        assert_predicate correction, :pending?
        assert_equal "book_facts", correction.source_queue
        assert_equal @user, correction.user
        assert_includes correction.notes, "Sources:"
        assert_includes correction.notes, "- #{URL}"
        assert_empty correction.correction_fields
      end

      test "appends to an open unleased agent correction" do
        first = file.data[:correction]
        result = file(notes: "A second finding about the same book here.", sources: ["https://example.com/b"])

        assert result.data[:appended]
        assert_equal first.id, result.data[:correction].id
        assert_includes first.reload.notes, NOTES
        assert_includes first.notes, "A second finding"
        assert_includes first.notes, "(book_facts)"
      end

      # A concurrent claim or resolve cannot be staged in a transactional test, so this pins the
      # mechanism: the candidate row is selected and locked in one statement, skipping a row
      # someone else holds, and the lock lasts until the append is written.
      test "locks the correction it appends to when selecting it" do
        file
        assert_queries_match(/FROM "corrections".*FOR UPDATE SKIP LOCKED/m) do
          assert file(notes: "A second finding about the same book here.").data[:appended]
        end
      end

      test "does not append to needs_human" do
        first = file.data[:correction]
        first.update!(status: :needs_human)
        result = file

        refute result.data[:appended]
        refute_equal first.id, result.data[:correction].id
      end

      test "reader correction is not appended to" do
        reader = ::Correction.create!(correctable: @book, notes: "reader note")
        result = file

        refute result.data[:appended]
        refute_equal reader.id, result.data[:correction].id
      end

      test "refuses while a correction on the book is leased" do
        ::Correction.create!(correctable: @book, notes: "reader note", lease_token: "t", lease_expires_at: 10.minutes.from_now)
        result = file

        refute_predicate result, :success?
        assert_equal :conflict, result.data[:reason]
        assert_equal 1, ::Correction.where(correctable: @book).count
      end

      test "expired lease does not block" do
        ::Correction.create!(correctable: @book, notes: "reader note", lease_token: "t", lease_expires_at: 1.minute.ago)

        assert_predicate file, :success?
      end

      test "append that would overflow creates a new row" do
        first = file.data[:correction]
        first.update_columns(notes: "x" * (::Correction::MAX_NOTES_LENGTH - 10))
        result = file

        refute result.data[:appended]
        refute_equal first.id, result.data[:correction].id
        assert_predicate result.data[:correction], :agent?
        assert_predicate result.data[:correction], :pending?
      end

      test "resolved and rejected agent rows are not appended to" do
        first = file.data[:correction]
        %i[resolved rejected].each do |status|
          first.update_columns(status: ::Correction.statuses.fetch(status))
          result = file

          refute result.data[:appended], status.to_s
          refute_equal first.id, result.data[:correction].id
          assert_predicate result.data[:correction], :pending?
          result.data[:correction].destroy!
        end
      end

      test "notes within the limit whose stored block would overflow are refused with a clear message" do
        result = file(notes: "n" * ::Correction::MAX_NOTES_LENGTH)

        assert_equal :invalid, result.data[:reason]
        assert_includes result.errors.join, "notes plus sources must fit in 10000 characters; shorten the notes"
        assert_empty ::Correction.where(correctable: @book)
      end

      test "a source over 2048 characters is refused" do
        assert_equal :invalid, file(sources: ["https://example.com/#{"a" * 2_048}"]).data[:reason]
        assert_predicate file(sources: ["https://example.com/#{"a" * 2_000}"]), :success?
      end

      test "NUL bytes and invalid UTF-8 are refused, not raised" do
        assert_equal :invalid, file(notes: "#{NOTES}\u0000").data[:reason]
        assert_equal :invalid, file(notes: "#{NOTES}\xFF".b).data[:reason]
        assert_equal :invalid, file(sources: ["https://example.com/a\u0000"]).data[:reason]
        assert_equal :invalid, file(sources: ["https://example.com/\xFF".b]).data[:reason]
        assert_empty ::Correction.where(correctable: @book)
      end

      test "rejects short notes" do
        result = file(notes: "a" * 19)

        assert_equal :invalid, result.data[:reason]
        assert_empty ::Correction.where(correctable: @book)
      end

      test "rejects non http sources" do
        ["javascript:alert(1)", "/relative"].each do |bad|
          assert_equal :invalid, file(sources: [bad]).data[:reason]
        end
        assert_equal :invalid, file(sources: Array.new(11) { "https://example.com/#{it}" }).data[:reason]
        assert_equal :invalid, file(sources: []).data[:reason]
      end

      test "rejects unknown queue key" do
        assert_equal :invalid, file(queue: "bogus").data[:reason]
      end

      test "queue may be nil" do
        result = file(queue: nil)

        assert_predicate result, :success?
        assert_nil result.data[:correction].source_queue
      end
    end
  end
end
