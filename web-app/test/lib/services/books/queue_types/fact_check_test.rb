require "test_helper"

module Services
  module Books
    module QueueTypes
      class FactCheckTest < ActiveSupport::TestCase
        Type = Services::Books::QueueTypes::FactCheck

        setup do
          @czech = Language.create!(name: "Czech", slug: "czech-fact-check")
          @book = ::Books::Book.create!(title: "Surprised by Sin", first_published_year: 1971, original_language: @czech)
        end

        def candidate_ids = Type.candidates(scope: "all").pluck(:id)

        def submit(book = @book, **attrs)
          ::Books::BookSubmission.create!({user: users(:admin_user), origin: :admin, input_method: :title_authors,
                                           typed_title: book.title, typed_author_names: ["A. Author"], status: :added,
                                           review_status: :not_needed, created_book: true, book: book}.merge(attrs))
        end

        def book_facts_row(book, facts, outcome: :applied, created_at: Time.current)
          Enrichment.create!(enrichable: book, kind: "books.book_facts", mode: :sourced, outcome: outcome, facts: facts, created_at: created_at)
        end

        def year_claim(value, confidence: "high", reason: "already_set")
          {"first_published_year" => {"value" => value, "confidence" => confidence, "applied" => false, "reason" => reason}}
        end

        test "candidates: a book an admin request created" do
          submit
          assert_includes candidate_ids, @book.id
        end

        test "candidates: a reader book once approved, not while pending" do
          submission = submit(origin: :reader, review_status: :pending)
          assert_not_includes candidate_ids, @book.id
          submission.update!(review_status: :approved)
          assert_includes candidate_ids, @book.id
        end

        test "candidates: not a book a request only matched" do
          submit(created_book: false)
          assert_not_includes candidate_ids, @book.id
        end

        test "candidates: a book whose latest book_facts row contradicts its year at high confidence" do
          book_facts_row(@book, year_claim(1967))
          assert_includes candidate_ids, @book.id
        end

        test "candidates: not at medium confidence, and not when the latest book_facts row agrees" do
          book_facts_row(@book, year_claim(1967, confidence: "medium"))
          assert_not_includes candidate_ids, @book.id
          book_facts_row(@book, year_claim(1971))
          assert_not_includes candidate_ids, @book.id
        end

        test "candidates: only the latest book_facts row counts" do
          book_facts_row(@book, year_claim(1967))
          book_facts_row(@book, year_claim(1971))
          assert_not_includes candidate_ids, @book.id
        end

        test "candidates: a contradicted original language" do
          book_facts_row(@book, {"original_language" => {"value" => "Slovak", "confidence" => "high", "reason" => "already_set"}})
          assert_includes candidate_ids, @book.id
          agreeing = ::Books::Book.create!(title: "Agreeing", original_language: @czech)
          book_facts_row(agreeing, {"original_language" => {"value" => " czech ", "confidence" => "high", "reason" => "already_set"}})
          assert_not_includes candidate_ids, agreeing.id
        end

        test "candidates: not a book already fact-checked; yes again when its only fact-check row failed" do
          submit
          row = Enrichment.create!(enrichable: @book, kind: "books.fact_check", mode: :agent, outcome: :applied)
          assert_not_includes candidate_ids, @book.id
          row.update!(outcome: :failed)
          assert_includes candidate_ids, @book.id
        end

        test "candidates: not a book with an open books.book_facts row" do
          submit
          %i[pending claimed submitted].each do |status|
            request = ::EnrichmentRequest.create!(enrichable: @book, kind: "books.book_facts", reason: "missing", status: status)
            assert_not_includes candidate_ids, @book.id, status.to_s
            request.update!(status: :done)
            assert_includes candidate_ids, @book.id, "done after #{status}"
            request.destroy!
          end
        end

        test "candidates: not a provisional book, nor one with a running enrichment run" do
          submit
          @book.update!(provisional: true)
          assert_not_includes candidate_ids, @book.id
          @book.update!(provisional: false)
          assert_includes candidate_ids, @book.id
          WorkflowRun.create!(workflow: ::Workflows::Books::BookEnrichment.workflow, definition_version: 1, enrichable: @book, initiated_by: "test", status: :running)
          assert_not_includes candidate_ids, @book.id
        end

        test "still_needed? is true for a public book even after it was checked, false for a provisional one" do
          Enrichment.create!(enrichable: @book, kind: "books.fact_check", mode: :agent, outcome: :applied)
          assert Type.still_needed?(@book)
          @book.update!(provisional: true)
          assert_not Type.still_needed?(@book)
        end

        test "payload, reference and prompt_locals feed the agent" do
          assert_equal @book.id, Type.payload(@book)["book_id"]
          assert_equal Type.answer_schema, Type.reference["answer_schema"]
          assert_equal [:fact_rules], Type.prompt_locals.keys
          assert Type.admin_changes?
          assert_equal 1, Type.version
        end

        test "apply writes through RecordAnswer and returns the row and outcome" do
          field = ->(verdict, value) { {"verdict" => verdict, "value" => value, "confidence" => "high", "sources" => ["https://example.org/a"]} }
          answer = {"recognized" => true, "note" => nil, "fields" => {
            "first_published_year" => field.call("corrected", 1967),
            "original_language" => field.call("confirmed", "Czech"),
            "title" => field.call("confirmed", @book.title),
            "subtitle" => field.call("confirmed", nil)
          }}
          request = ::EnrichmentRequest.create!(enrichable: @book, kind: "books.fact_check", reason: "missing", status: :submitted,
            answer: answer, sources: ["https://example.org/a", "https://example.org/a"], resolved_by: users(:admin_user))

          result = Type.apply(request)

          assert result.success?
          assert_equal "applied", result.data[:outcome]
          assert_equal request.id, result.data[:enrichment].facts["queue_request_id"]["value"]
          assert_equal 1967, @book.reload.first_published_year
        end

        test "the answer schema validates a complete answer and rejects a missing field" do
          field = {"verdict" => "confirmed", "value" => "x", "confidence" => "high", "sources" => ["https://example.org"]}
          answer = {"recognized" => true, "note" => nil, "fields" => {
            "first_published_year" => field.merge("value" => 1967), "original_language" => field,
            "title" => field, "subtitle" => field.merge("value" => nil)
          }}
          schema = JSONSchemer.schema(Type.answer_schema)
          assert schema.valid?(answer)
          assert_not schema.valid?(answer.merge("fields" => answer["fields"].except("subtitle")))
        end

        test "a fill inserts each candidate once with reason missing" do
          submit
          Services::EnrichmentQueue::Fill.call(kind: "books.fact_check", scope: "all", limit: nil)
          Services::EnrichmentQueue::Fill.call(kind: "books.fact_check", scope: "all", limit: nil)
          assert_equal ["missing"], ::EnrichmentRequest.where(kind: "books.fact_check").distinct.pluck(:reason)
          assert_equal 1, ::EnrichmentRequest.where(kind: "books.fact_check", enrichable: @book).count
        end

        test "the hourly fill is scheduled for every book" do
          entry = YAML.load_file(Rails.root.join("config/schedule.yml")).fetch("books_fact_check_fill")
          assert_equal "EnrichmentQueue::FillJob", entry["class"]
          assert_equal ["books.fact_check", "all", nil], entry["args"]
          assert_equal "15 * * * *", entry["cron"]
        end
      end
    end
  end
end
