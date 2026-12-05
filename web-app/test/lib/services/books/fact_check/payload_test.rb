require "test_helper"

module Services
  module Books
    module FactCheck
      class PayloadTest < ActiveSupport::TestCase
        setup do
          @czech = Language.create!(name: "Czech", slug: "czech-payload")
          @book = ::Books::Book.create!(title: "Surprised by Sin", first_published_year: 1971, original_language: @czech)
        end

        def ledger(book, kind, mode, facts, at: Time.current)
          Enrichment.create!(enrichable: book, kind: kind, mode: mode, outcome: :applied, facts: facts, created_at: at)
        end

        def submit(**attrs)
          ::Books::BookSubmission.create!({user: users(:admin_user), origin: :admin, input_method: :title_authors,
                                           typed_title: "Surprised by Sin", typed_author_names: ["A. Author"], status: :added,
                                           review_status: :pending, created_book: true, book: @book}.merge(attrs))
        end

        test "fields carry the stored value, who wrote it and whether a person protected it" do
          ledger(@book, "books.goodreads", :knowledge, {"first_published_year" => {"value" => 1971, "applied" => true}})
          @book.human_set_fields.create!(field_name: "title", set_by: users(:admin_user), set_via: :api)

          fields = Payload.call(@book)["fields"]
          assert_equal({"value" => 1971, "written_by" => "books.goodreads knowledge", "protected" => false}, fields["first_published_year"])
          assert_equal true, fields["title"]["protected"]
          assert_equal "unknown", fields["subtitle"]["written_by"]
          assert_equal "Czech", fields["original_language"]["value"]
        end

        test "claims list every year and language our steps gave, oldest first" do
          ledger(@book, "books.goodreads", :knowledge, {"first_published_year" => {"value" => 1971, "applied" => true}}, at: 2.days.ago)
          ledger(@book, "books.book_facts", :sourced, {"first_published_year" => {"value" => 1967, "confidence" => "high", "applied" => false, "reason" => "already_set"},
                                                       "original_language" => {"value" => "Czech", "confidence" => "high", "applied" => false}}, at: 1.day.ago)
          claims = Payload.call(@book)["claims"]
          assert_equal [1971, 1967], claims["first_published_year"].map { it["value"] }
          assert_equal ["Czech"], claims["original_language"].map { it["value"] }
          assert_equal %w[step mode value confidence applied on], claims["first_published_year"].last.keys
        end

        test "a book from an admin request is new_book and carries the request" do
          submit
          payload = Payload.call(@book)
          assert_equal "new_book", payload["reason"]
          assert_equal %w[method typed_title typed_author_names raw_input list_id list_position candidates].sort, payload["submission"].keys.sort
          assert_equal "title_authors", payload["submission"]["method"]
          assert_equal @book.id, payload["book_id"]
        end

        test "candidates are trimmed, name their source and key, and mark the chosen one" do
          decision = MatchDecision.create!(finder: "DataImporters::Books::Book::Finder", outcome: 1, confidence: 3, decided_by: 2,
            query: {"title" => "Surprised by Sin"}, selected_index: 1, candidates: [
              {"record_type" => "Books::Book", "record_id" => 42, "external_source" => nil, "external_key" => nil,
               "sources" => ["opensearch"], "scores" => {}, "evidence" => {"title" => "Local", "year" => 1900, "creators" => ["A"]}},
              {"record_type" => nil, "record_id" => nil, "external_source" => "open_library", "external_key" => "OL1W",
               "sources" => ["open_library"], "scores" => {}, "evidence" => {"external_title" => "Remote", "external_year" => 1967,
                                                                             "external_creators" => ["B"], "external_verdict" => "accept"}},
              {"record_type" => "Books::Book", "record_id" => 7, "external_source" => "open_library", "external_key" => "OL2W",
               "sources" => ["open_library"], "scores" => {}, "evidence" => {"external_title" => "Both", "external_year" => 1970,
                                                                             "external_creators" => ["C"], "external_verdict" => "reject"}}
            ])
          submit(match_decision: decision)
          assert_equal [
            {"source" => "local", "key" => "Books::Book:42", "title" => "Local", "year" => 1900, "creators" => ["A"], "chosen" => true},
            {"source" => "open_library", "key" => "OL1W", "title" => "Remote", "year" => 1967, "creators" => ["B"], "chosen" => true},
            {"source" => "open_library", "key" => "OL2W", "title" => "Both", "year" => 1970, "creators" => ["C"], "chosen" => false}
          ], Payload.call(@book)["submission"]["candidates"]
        end

        test "a request that matched an existing book does not make it new_book" do
          submit(created_book: false)
          payload = Payload.call(@book)
          assert_equal "conflict", payload["reason"]
          assert_nil payload["submission"]
        end

        test "a rejected reader request does not count" do
          submit(user: users(:regular_user), origin: :reader, review_status: :rejected)
          assert_nil Payload.submission_for(@book)
        end
      end
    end
  end
end
