# frozen_string_literal: true

require "test_helper"

module DataImporters
  module Books
    module Book
      class FinderTest < ActiveSupport::TestCase
        BASE_URL = "http://open-library.test:8080"
        SEARCH = ::Search::Books::Search::BookByTitleAndAuthors

        def setup
          # The author list check is off unless production opts in; these tests cover it switched on.
          Rails.application.config.x.author_duplicates.stubs(:import_check_enabled).returns(true)
          client = ::Books::OpenLibrary::Client.new(
            config: ::Books::OpenLibrary::Configuration.new(base_url: BASE_URL),
            breaker: ::Books::OpenLibrary::CircuitBreaker.new(
              key: "test:finder:open_library", failure_threshold: 5, cooldown: 60,
              redis: ::Books::OpenLibrary::FakeRedis.new
            )
          )
          @finder = Finder.new(open_library_client: client)
          @war_and_peace = books_books(:war_and_peace)
          @crime = books_books(:crime_and_punishment)
          @task = stub("select_candidate_task")
          SEARCH.stubs(:call).returns([])
          stub_resolve(resolve_response(verdict: "abstain"))
          # Most tests are about something else: the author list is never asked unless a test says so.
          stub_author_list(asked: false)
        end

        # ---- helpers ----------------------------------------------------------

        def hit(book, score = 9.0)
          {id: book.id.to_s, score: score, source: {}}
        end

        def stub_ai(data)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).returns(@task)
          @task.stubs(:call).returns(::Services::Ai::Result.new(success: true, data: data, ai_chat: ai_chats(:general_chat)))
        end

        def author_list_result(book: nil, confidence: "high", asked: true, success: true, chat: nil)
          return ::Services::Books::AuthorDuplicates::IncomingBook::Result.new(success?: true, errors: [], data: {asked: false}) unless asked
          return ::Services::Books::AuthorDuplicates::IncomingBook::Result.new(success?: false, errors: ["boom"], data: {asked: true}) unless success

          ::Services::Books::AuthorDuplicates::IncomingBook::Result.new(success?: true, errors: [], data: {
            asked: true, book: book, confidence: confidence, reason: "It is the Italian title of the novel.",
            ai_chat: chat || ai_chats(:ranking_chat)
          })
        end

        def stub_author_list(**options)
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).returns(author_list_result(**options))
        end

        def expect_author_list(**options)
          ::Services::Books::AuthorDuplicates::IncomingBook.expects(:call).with(**options[:with]).returns(author_list_result(**options.except(:with)))
        end

        def expect_no_author_list
          ::Services::Books::AuthorDuplicates::IncomingBook.expects(:call).never
        end

        def expect_no_ai
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.expects(:new).never
        end

        def work_record(key:, title:, authors: [], declared_year: nil, redirected_from: [])
          {
            "key" => {"source" => "openlibrary", "key" => key}, "title" => title, "subtitle" => nil, "description" => nil,
            "authors" => authors.each_with_index.map { |name, i| {"key" => {"source" => "openlibrary", "key" => "OL#{i}A"}, "name" => name} },
            "subjects" => [], "year_evidence" => {"declared_year" => declared_year}, "popularity" => nil,
            "redirected_from" => redirected_from.map { |k| {"source" => "openlibrary", "key" => k} }
          }
        end

        def ol_candidate(key:, verdict:, score:, record:)
          {"key" => {"source" => "openlibrary", "key" => key}, "score" => score, "rules" => ["title_author"], "margin" => 0.2,
           "verdict" => verdict, "evidence" => {}, "conflicts" => [], "diff" => [], "record" => record}
        end

        def resolve_response(verdict:, key: nil, candidates: [], reason: "test")
          {
            "source_version" => {"source" => "openlibrary", "dump_date" => "2026-07-31", "normalizer_version" => 1, "pipeline_version" => 1, "matcher_version" => 2},
            "data" => {
              "decision" => {"verdict" => verdict, "key" => key && {"source" => "openlibrary", "key" => key}, "score" => 0.9, "margin" => 0.3, "reason" => reason},
              "guards_tripped" => [], "volume_guards_tripped" => [], "candidates" => candidates
            }
          }
        end

        def stub_resolve(body)
          WebMock.reset!
          stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 200, body: body.to_json)
        end

        # ---- blinded mode -----------------------------------------------------

        test "blinded finder ignores a legacy-held ISBN" do
          @war_and_peace.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780000000001", source: :legacy)
          client = mock("open_library_client")
          client.expects(:resolve).never
          client.expects(:identifier).never
          expect_no_ai
          finder = Finder.new(open_library_client: client, open_library: :none,
            identifier_sources: Finder::TRUSTED_IDENTIFIER_SOURCES)
          query = ImportQuery.new(title: "Zzyzx Unrelated Title", author_names: ["Nobody Known"], isbn13: ["9780000000001"])

          match = finder.call(query: query)

          assert match.unmatched?
        end

        def book_with_alternate_title(alternate, source:, status: :kept)
          author = ::Books::Author.create!(name: "Robert Greene")
          book = ::Books::Book.create!(title: "The Concise Test Strategies", alternate_titles: [alternate])
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          AlternateTitle.create!(titleable: book, title: alternate, source: source, status: status)
          SEARCH.stubs(:call).returns([hit(book)])
          book
        end

        def blinded_finder
          Finder.new(open_library: :none, identifier_sources: Finder::TRUSTED_IDENTIFIER_SOURCES,
            alternate_title_sources: Finder::TRUSTED_ALTERNATE_TITLE_SOURCES)
        end

        test "blinded finder ignores a legacy alternate title" do
          book = book_with_alternate_title("The Test Strategies", source: :legacy)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("AI unavailable")
          query = ImportQuery.new(title: "The Test Strategies", author_names: ["Robert Greene"])

          match = blinded_finder.call(query: query)

          # No rule match; the AI is down here, so the finder falls back to unmatched.
          assert_equal [:unmatched, :fallback], [match.outcome, match.decided_by]
          assert_empty match.candidates.first.evidence[:alternate_titles]

          # The default finder still trusts the legacy array: behaviour unchanged.
          expect_no_ai
          legacy = Finder.new(open_library: :none).call(query: query)
          assert_equal [book, :rule], [legacy.record, legacy.decided_by]
        end

        test "blinded finder still counts a kept alternate title from a trusted source" do
          book = book_with_alternate_title("The Test Strategies", source: :admin)
          expect_no_ai

          match = blinded_finder.call(query: ImportQuery.new(title: "The Test Strategies", author_names: ["Robert Greene"]))

          assert_equal [book, :rule], [match.record, match.decided_by]
          assert_equal ["The Test Strategies"], match.candidates.first.evidence[:alternate_titles]
        end

        test "blinded finder ignores an alternate title written by a merge" do
          book_with_alternate_title("The Test Strategies", source: :merge)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("AI unavailable")

          match = blinded_finder.call(query: ImportQuery.new(title: "The Test Strategies", author_names: ["Robert Greene"]))

          assert_equal :unmatched, match.outcome
        end

        test "blinded finder ignores a removed alternate title" do
          book_with_alternate_title("The Test Strategies", source: :admin, status: :removed)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("AI unavailable")

          match = blinded_finder.call(query: ImportQuery.new(title: "The Test Strategies", author_names: ["Robert Greene"]))

          assert_equal :unmatched, match.outcome
        end

        test "unknown open_library mode still raises" do
          assert_raises(ArgumentError) { Finder.new(open_library: :bogus) }
        end

        # ---- AI context (Goodreads import spec §4) ----------------------------

        test "the AI is shown the query's series and its other credited names" do
          query = ImportQuery.new(title: "The Final Empire", author_names: ["Brandon Sanderson"],
            series_name: "Mistborn", series_number: "1", context_author_names: ["Ken Liu"])

          assert_equal "The Final Empire | by Brandon Sanderson | series: Mistborn #1 | also credited, role unknown: Ken Liu",
            @finder.describe_query(query)
        end

        test "the AI prompt carries that context" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.expects(:new)
            .with(has_entry(:query_line, regexp_matches(/series: Epics #2/))).returns(@task)
          @task.stubs(:call).returns(::Services::Ai::Result.new(success: true, ai_chat: ai_chats(:general_chat),
            data: {selected_index: 0, confidence: "high", reasoning: "no", same_entity_groups: []}))

          @finder.call(query: ImportQuery.new(title: "War and Peace Reconsidered", author_names: ["Leo Tolstoy"],
            series_name: "Epics", series_number: "2"))
        end

        test "an other credited name never counts as a creator" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai(selected_index: 0, confidence: "high", reasoning: "different author", same_entity_groups: [])
          query = ImportQuery.new(title: "War and Peace", author_names: ["Somebody Else"], year: 1869,
            context_author_names: ["Leo Tolstoy"])

          # Were Leo Tolstoy counted as a creator, rule 4 (exact title, creator
          # and year) would match War and Peace before the AI was asked.
          assert @finder.call(query: query).unmatched?
        end

        # ---- identifiers (rule 1) ----------------------------------------------

        test "a corroborated Open Library key hit is a certain identifier match and stops gathering" do
          SEARCH.expects(:call).never
          expect_no_ai
          query = ImportQuery.new(title: "Crime and Punishment", open_library_work_key: identifiers(:crime_and_punishment_openlibrary).value)

          match = @finder.call(query: query)

          assert_equal [@crime, :certain, :identifier], [match.record, match.confidence, match.decided_by]
          assert_equal({type: "books_work_openlibrary_id", value: "OL262758W"}, match.candidates.first.evidence[:matched_identifier])
          assert_not_requested(:post, "#{BASE_URL}/resolve")
        end

        test "an identifier-only query is corroborated by definition: ISBN-13 and Goodreads hits are certain" do
          assert_equal @war_and_peace, @finder.call(query: ImportQuery.new(title: nil, isbn13: [identifiers(:war_and_peace_isbn13).value])).record
          assert_equal books_books(:of_mice_and_men), @finder.call(query: ImportQuery.new(title: nil, goodreads_id: [identifiers(:of_mice_and_men_goodreads).value])).record
        end

        test "an identifier hit whose record disagrees on title and creators is not decisive: gathering continues and the AI decides" do
          query = ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"], open_library_work_key: identifiers(:crime_and_punishment_openlibrary).value)
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.expects(:new).with { |args| args[:candidate_lines].size == 2 }.returns(@task)
          @task.stubs(:call).returns(::Services::Ai::Result.new(success: true, data: {selected_index: 1, confidence: "medium", reasoning: "The key is authoritative.", same_entity_groups: []}, ai_chat: ai_chats(:general_chat)))

          match = @finder.call(query: query)

          assert_equal [@crime, :medium, :ai], [match.record, match.confidence, match.decided_by]
          assert match.needs_review?
          assert_equal [@crime, @war_and_peace], match.candidates.map(&:record)
          assert_requested(:post, "#{BASE_URL}/resolve")
        end

        test "two books holding the same ISBN are an identifier collision: one is chosen and the pair is flagged" do
          value = identifiers(:war_and_peace_isbn13).value
          @crime.identifiers.create!(identifier_type: :books_work_isbn13, value: value)

          match = @finder.call(query: ImportQuery.new(title: nil, isbn13: [value]))

          assert_includes [@war_and_peace, @crime], match.record
          assert match.decision.certain?
          pair = DuplicateCandidate.find_by(item_type: "Books::Book", item_a_id: [@war_and_peace.id, @crime.id].min, item_b_id: [@war_and_peace.id, @crime.id].max)
          assert pair.raised_by_identifier_collision?
          assert_equal match.decision, pair.match_decision
        end

        # ---- exact (rule 4) ----------------------------------------------------

        test "an exact title and author match, case-insensitively, is a high-confidence rule match" do
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "war and peace", author_names: ["LEO TOLSTOY"]))

          assert_equal [@war_and_peace, :high, :rule], [match.record, match.confidence, match.decided_by]
          assert_includes match.candidates.first.sources, :exact
          assert_not match.needs_review?
        end

        test "an author's alternate name satisfies the exact source and the creator agreement" do
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Lev Tolstoy"]))

          assert_equal [@war_and_peace, :rule], [match.record, match.decided_by]
        end

        test "the query is normalized the way the models store titles and names" do
          author = ::Books::Author.create!(name: "Kathleen Alcott")
          book = ::Books::Book.create!(title: "The Secret Lives")
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)

          # U+202F NARROW NO-BREAK SPACE between the names, as real external
          # data carries it (NameNormalizer's whole reason to exist -- see
          # its comment). The stored author name is plain ASCII (the model
          # normalizes on save regardless), so this only passes if the
          # finder normalizes the QUERY the same way before comparing.
          match = @finder.call(query: ImportQuery.new(title: "The Secret Lives", author_names: ["Kathleen Alcott"]))

          assert_equal book, match.record
        end

        test "an author's initials written differently still make an exact title-and-author match" do
          author = ::Books::Author.create!(name: "J. D. Salinger")
          book = ::Books::Book.create!(title: "Nine Stories")
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Nine Stories", author_names: ["J.D. Salinger"]))

          assert_equal [book, :high, :rule], [match.record, match.confidence, match.decided_by]
        end

        test "creators_agree? folds initials but the same title by different initials is no match" do
          author = ::Books::Author.create!(name: "J. D. Salinger")
          book = ::Books::Book.create!(title: "Nine Stories")
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          expect_no_ai

          assert @finder.creators_agree?(ImportQuery.new(title: "Nine Stories", author_names: ["J D Salinger"]), book)
          assert_not @finder.creators_agree?(ImportQuery.new(title: "Nine Stories", author_names: ["J. Salinger"]), book)
          assert_nil @finder.call(query: ImportQuery.new(title: "Nine Stories", author_names: ["J. Salinger"])).record
        end

        test "a title with no author names is never an exact match: the candidate goes to the AI" do
          stub_ai({selected_index: 0, confidence: "low", reasoning: "Ambiguous.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "War and Peace"))

          assert match.unmatched?
          assert_equal [@war_and_peace], match.candidates.map(&:record)
          assert_equal :ai, match.decided_by
        end

        test "the exact source's local candidate carries book_kind and alternate_titles as evidence" do
          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          candidate = match.candidates.first
          assert_equal ["standalone", ["Voyna i mir"]], candidate.evidence.values_at(:book_kind, :alternate_titles)
        end

        test "describe_candidate marks a collection" do
          combo = books_books(:combo_steinbeck)
          candidate = Candidate.new(record: combo, sources: [:exact], evidence: {title: combo.title, book_kind: "collection"})

          assert_match(/\| collection\z/, @finder.describe_candidate(candidate))
        end

        # ---- subtitles ---------------------------------------------------------

        def johnson(title, subtitle = nil, year: nil, author: nil)
          author ||= ::Books::Author.create!(name: "Hans Trefousse")
          book = ::Books::Book.create!(title: title, subtitle: subtitle, first_published_year: year)
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          book
        end

        def johnson_query(title, subtitle: nil, year: nil)
          ImportQuery.new(title: title, subtitle: subtitle, author_names: ["Hans Trefousse"], year: year)
        end

        test "a whole title matches the book that holds it as title and subtitle, by rule" do
          book = johnson("Andrew Johnson", "A Biography")
          expect_no_ai

          match = @finder.call(query: johnson_query("Andrew Johnson: A Biography"))

          assert_equal [book, :high, :rule], [match.record, match.confidence, match.decided_by]
          assert_includes match.candidates.first.sources, :exact
        end

        test "a title and subtitle match the book that holds them as one title, by rule" do
          book = johnson("Andrew Johnson: A Biography")
          expect_no_ai

          match = @finder.call(query: johnson_query("Andrew Johnson", subtitle: "A Biography"))

          assert_equal [book, :rule], [match.record, match.decided_by]
        end

        test "a whole title still matches a book that holds it whole" do
          book = johnson("Andrew Johnson: A Biography")
          expect_no_ai

          assert_equal book, @finder.call(query: johnson_query("Andrew Johnson: A Biography")).record
        end

        test "sharing only the part before the colon is a candidate for the AI, never a rule match" do
          book = johnson("Andrew Johnson", "Seventeenth President")
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Another book.", same_entity_groups: []})

          match = @finder.call(query: johnson_query("Andrew Johnson: A Biography"))

          assert_equal [[book], :unmatched, :ai], [match.candidates.map(&:record), match.outcome, match.decided_by]
        end

        test "the whole-title match is found among many books that share the part before the colon" do
          author = ::Books::Author.create!(name: "Hans Trefousse")
          6.times { |i| johnson("Andrew Johnson", "Part #{i}", author: author) }
          book = johnson("Andrew Johnson", "A Biography", author: author)
          expect_no_ai

          assert_equal book, @finder.call(query: johnson_query("Andrew Johnson: A Biography")).record
        end

        test "a whole-title match still has to agree on the year and the author" do
          johnson("Andrew Johnson", "A Biography", year: 1950)
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Another book.", same_entity_groups: []})

          assert_equal :ai, @finder.call(query: johnson_query("Andrew Johnson: A Biography", year: 1990)).decided_by
          other = @finder.call(query: ImportQuery.new(title: "Andrew Johnson: A Biography", author_names: ["Someone Else"]))
          assert_equal [], other.candidates
        end

        test "with no author, the part before the colon finds nothing" do
          johnson("Andrew Johnson", "Seventeenth President")

          assert_equal [], @finder.call(query: ImportQuery.new(title: "Andrew Johnson: A Biography")).candidates
        end

        test "a closing series note does not stop an exact match" do
          book = johnson("Andrew Johnson", "A Biography")
          expect_no_ai

          match = @finder.call(query: johnson_query("Andrew Johnson: A Biography (American Presidents Book 17)"))

          assert_equal [book, :rule], [match.record, match.decided_by]
        end

        test "a closing bracket that may name another book is left to the AI" do
          johnson("Andrew Johnson")
          stub_ai({selected_index: 0, confidence: "high", reasoning: "A comic.", same_entity_groups: []})

          ["Andrew Johnson (Classics Illustrated)", "Andrew Johnson (Volume 2)"].each do |title|
            match = @finder.call(query: johnson_query(title))
            assert_equal [:unmatched, :ai, 1], [match.outcome, match.decided_by, match.candidates.size], title
          end
        end

        test "search also looks for the title without its subtitle and brackets, when the query names an author" do
          book = johnson("Andrew Johnsen")
          rest = {authors: ["Hans Trefousse"], year: nil, size: 5}
          SEARCH.expects(:call).with(title: "Andrew Johnson: A Biography (Penguin Lives)", **rest).returns([])
          SEARCH.expects(:call).with(title: "Andrew Johnson", **rest).returns([hit(book)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "No.", same_entity_groups: []})

          match = @finder.call(query: johnson_query("Andrew Johnson: A Biography (Penguin Lives)"))

          assert_equal [book], match.candidates.map(&:record)
        end

        test "that second search keeps only books whose author agrees, so another author's title costs no AI call" do
          SEARCH.stubs(:call).with(has_entry(:title, "Andrew Johnson: A Biography")).returns([])
          SEARCH.stubs(:call).with(has_entry(:title, "Andrew Johnson")).returns([hit(@crime)])
          expect_no_ai

          match = @finder.call(query: johnson_query("Andrew Johnson: A Biography"))

          assert_equal [:unmatched, []], [match.outcome, match.candidates]
        end

        test "the first search still offers other authors' books to the AI" do
          SEARCH.stubs(:call).with(has_entry(:title, "Andrew Johnson: A Biography")).returns([hit(@crime)])
          SEARCH.stubs(:call).with(has_entry(:title, "Andrew Johnson")).returns([])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "No.", same_entity_groups: []})

          assert_equal [@crime], @finder.call(query: johnson_query("Andrew Johnson: A Biography")).candidates.map(&:record)
        end

        test "search runs once for a title with no subtitle or bracket, and for a query with no author" do
          SEARCH.expects(:call).with(has_entry(:title, "Andrew Johnson")).once.returns([])
          @finder.call(query: johnson_query("Andrew Johnson"))

          SEARCH.expects(:call).with(has_entry(:title, "Andrew Johnson: A Biography")).once.returns([])
          @finder.call(query: ImportQuery.new(title: "Andrew Johnson: A Biography"))
        end

        test "the AI sees subtitles on both sides and is told the shared part may be a series" do
          book = johnson("Andrew Johnson", "Seventeenth President")
          candidate = Candidate.new(record: book, sources: [:exact], evidence: @finder.summarize(book))

          assert_match(/Andrew Johnson \| by Hans Trefousse.*\| subtitle: Seventeenth President/, @finder.describe_candidate(candidate))
          assert_equal "Andrew Johnson | by Hans Trefousse | subtitle: A Biography",
            @finder.describe_query(johnson_query("Andrew Johnson", subtitle: "A Biography"))
          assert_match(/subtitle/i, @finder.send(:domain_guidance))
        end

        # ---- the negative class -----------------------------------------------

        test "same title, different author: not exact, the AI decides, and 'none' is unmatched" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Different author.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Someone Else"]))

          assert match.unmatched?
          assert_equal [@war_and_peace], match.candidates.map(&:record)
          assert_equal [[:opensearch]], match.candidates.map(&:sources), "the exact source must not match a different author"
          assert_equal :ai, match.decided_by
        end

        test "same author, different title: no candidates from any source is a high-confidence unmatched" do
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Anna Karenina", author_names: ["Leo Tolstoy"]))

          assert_equal [:unmatched, :high, :rule], [match.outcome, match.confidence, match.decided_by]
          assert_equal [], match.candidates
          assert_match(/4 sources/, match.reason)
        end

        test "a near spelling reaches the AI through OpenSearch and a confident selection is a match" do
          SEARCH.expects(:call).with(title: "War & Peace", authors: ["Leo Tolstoy"], year: nil, size: 5).returns([hit(@war_and_peace, 11.2)])
          stub_ai({selected_index: 1, confidence: "high", reasoning: "Same work.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "War & Peace", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :high, :ai], [match.record, match.confidence, match.decided_by]
          assert_equal({opensearch: 11.2}, match.candidates.first.scores)
          assert_not match.needs_review?
        end

        test "a translated alternate title found by OpenSearch is an exact match by rule" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Voyna i mir", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :high, :rule], [match.record, match.confidence, match.decided_by]
        end

        test "a year more than two apart blocks the exact rule" do
          stub_ai({selected_index: 0, confidence: "medium", reasoning: "Different year.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"], year: 1990))

          assert match.unmatched?
          assert_equal :ai, match.decided_by
        end

        # ---- Open Library (rules 2 and 5) ---------------------------------------

        test "a book holding the accepted work as a duplicate key blocks a create and is a candidate with no verdict" do
          ::Identifier.create!(identifiable: @crime, identifier_type: :books_work_openlibrary_duplicate_id, value: "OL999W")
          stub_resolve(resolve_response(verdict: "accept", key: "OL999W", candidates: [ol_candidate(key: "OL999W", verdict: "accept", score: 0.95, record: work_record(key: "OL999W", title: "The Brothers Karamazov", authors: ["Fyodor Dostoevsky"]))]))
          stub_ai({selected_index: 0, confidence: "high", reasoning: "A different novel.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "The Brothers Karamazov", author_names: ["Fyodor Dostoevsky"]))

          assert_equal [:unmatched, :ai], [match.outcome, match.decided_by]
          holder = match.candidates.find { |candidate| candidate.record == @crime }
          assert_equal ["OL999W", "OL999W"], [holder.external_key, holder.evidence[:external_duplicate_of]]
          assert_nil holder.external_verdict
        end

        test "a duplicate-key holder beside the accepted key's holder is flagged as a pair" do
          ::Identifier.create!(identifiable: @war_and_peace, identifier_type: :books_work_openlibrary_id, value: "OL999W")
          ::Identifier.create!(identifiable: @crime, identifier_type: :books_work_openlibrary_duplicate_id, value: "OL999W")
          stub_resolve(resolve_response(verdict: "accept", key: "OL999W", candidates: [ol_candidate(key: "OL999W", verdict: "accept", score: 0.95, record: work_record(key: "OL999W", title: "War and Peace", authors: ["Leo Tolstoy"]))]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :certain], [match.record, match.confidence]
          ids = [@war_and_peace.id, @crime.id]
          assert ::DuplicateCandidate.exists?(item_type: "Books::Book", item_a_id: ids.min, item_b_id: ids.max)
        end

        test "an Open Library accept on a key a local book holds, corroborated by the title, is a certain match with the resolution kept" do
          key = identifiers(:crime_and_punishment_openlibrary).value
          stub_resolve(resolve_response(verdict: "accept", key: key, candidates: [ol_candidate(key: key, verdict: "accept", score: 0.95, record: work_record(key: key, title: "Crime and Punishment"))]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Crime and Punishment", author_names: ["Fyodor Dostoevsky"]))

          assert_equal [@crime, :certain, :identifier], [match.record, match.confidence, match.decided_by]
          assert_equal key, match.external.external_key
          assert match.external_resolution.accept?
          assert_match(/open_library accepted #{key}/, match.reason)
        end

        test "an Open Library accept on a key a local book holds, with only the author agreeing, is left to the AI" do
          ::Identifier.create!(identifiable: @war_and_peace, identifier_type: :books_work_openlibrary_id, value: "OL4000W")
          stub_resolve(resolve_response(verdict: "accept", key: "OL4000W", candidates: [ol_candidate(key: "OL4000W", verdict: "accept", score: 0.95, record: work_record(key: "OL4000W", title: "Anna Karenina", authors: ["Leo Tolstoy"]))]))
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Anna Karenina is a different Tolstoy novel.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "Anna Karenina", author_names: ["Leo Tolstoy"]))

          assert_equal [:unmatched, :ai], [match.outcome, match.decided_by]
        end

        test "an Open Library accept on a key a local book holds, agreeing on an alternate title, is a certain match" do
          ::Identifier.create!(identifiable: @war_and_peace, identifier_type: :books_work_openlibrary_id, value: "OL4000W")
          stub_resolve(resolve_response(verdict: "accept", key: "OL4000W", candidates: [ol_candidate(key: "OL4000W", verdict: "accept", score: 0.95, record: work_record(key: "OL4000W", title: "Voyna i mir", authors: ["Leo Tolstoy"]))]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Voyna i mir", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :certain, :identifier], [match.record, match.confidence, match.decided_by]
        end

        test "external_accept_corroborated? needs the title to agree, unless the query carries nothing to compare" do
          candidate = DataImporters::Candidate.new(record: @war_and_peace)

          assert @finder.external_accept_corroborated?(ImportQuery.new(title: "War and Peace", author_names: ["Nobody"]), candidate)
          assert_not @finder.external_accept_corroborated?(ImportQuery.new(title: "Anna Karenina", author_names: ["Leo Tolstoy"]), candidate)
          assert @finder.external_accept_corroborated?(ImportQuery.new(title: nil, isbn13: ["9780140447934"]), candidate)
        end

        test "an Open Library accept on a key nobody holds, with no local candidates, is a high-confidence unmatched with the external set" do
          stub_resolve(resolve_response(verdict: "accept", key: "OL999W", candidates: [ol_candidate(key: "OL999W", verdict: "accept", score: 0.95, record: work_record(key: "OL999W", title: "The Brothers Karamazov", authors: ["Fyodor Dostoevsky"], declared_year: 1880))]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "The Brothers Karamazov", author_names: ["Fyodor Dostoevsky"]))

          assert_equal [:unmatched, :high, :rule], [match.outcome, match.confidence, match.decided_by]
          assert_equal "OL999W", match.external.external_key
          assert_equal ["The Brothers Karamazov", ["Fyodor Dostoevsky"], 1880], match.external.evidence.values_at(:title, :creators, :year)
          assert match.external_resolution.accept?
          assert_equal "OL999W", match.decision.candidates.first["external_key"]
        end

        test "an Open Library accept on a new key that an old key held locally redirects to is a certain match" do
          held = identifiers(:crime_and_punishment_openlibrary).value
          candidate = ol_candidate(key: "OL1000W", verdict: "accept", score: 0.95, record: work_record(key: "OL1000W", title: "Crime and Punishment"))
            .merge("redirect_sources" => [{"source" => "openlibrary", "key" => held}])
          stub_resolve(resolve_response(verdict: "accept", key: "OL1000W", candidates: [candidate]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Crime and Punishment", author_names: ["Fyodor Dostoevsky"]))

          assert_equal [@crime, :certain, :identifier], [match.record, match.confidence, match.decided_by]
        end

        test "an Open Library accept on a key nobody holds is no reason to create when a local book holds a duplicate of it" do
          held = identifiers(:crime_and_punishment_openlibrary).value
          body = resolve_response(verdict: "accept", key: "OL999W",
            candidates: [ol_candidate(key: "OL999W", verdict: "accept", score: 0.95, record: work_record(key: "OL999W", title: "Crime & Punishment (Penguin Classics)", authors: ["Fyodor Dostoevsky"]))])
          body["data"]["decision"]["duplicates"] = [{"source" => "openlibrary", "key" => held}]
          stub_resolve(body)
          stub_ai({selected_index: 1, confidence: "high", reasoning: "Same novel.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "Crime & Punishment (Penguin Classics)", author_names: ["Fyodor Dostoevsky"]))

          assert_equal [:matched, @crime, :ai], [match.outcome, match.record, match.decided_by]
        end

        test "an Open Library abstain with candidates alongside a local exact match: the exact rule still decides and the externals are recorded" do
          stub_resolve(resolve_response(verdict: "abstain", candidates: [ol_candidate(key: "OL5W", verdict: "abstain", score: 0.4, record: work_record(key: "OL5W", title: "War and Peace"))]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :rule], [match.record, match.decided_by]
          assert_equal [@war_and_peace, nil], match.candidates.map(&:record)
          assert_equal "OL5W", match.candidates.last.external_key
        end

        test "the service failing is a failed source: the exact match stands but a high confidence is capped at medium" do
          WebMock.reset!
          stub_request(:post, "#{BASE_URL}/resolve").to_return(status: 500, body: "down")

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          assert_equal [@war_and_peace, :medium, :rule], [match.record, match.confidence, match.decided_by]
          assert_equal ["open_library"], match.sources_failed
          assert match.needs_review?
        end

        test "only one HTTP request is made, the resolve" do
          @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          assert_requested(:post, "#{BASE_URL}/resolve", times: 1)
        end

        # ---- verify, exclude, subject ----------------------------------------

        test "verify: true disables the identifier early exit, runs every source and records verify on the decision" do
          key = identifiers(:crime_and_punishment_openlibrary).value
          SEARCH.expects(:call).once.returns([])
          stub_ai({selected_index: 1, confidence: "high", reasoning: "Same key.", same_entity_groups: []})

          match = @finder.call(query: ImportQuery.new(title: "Crime and Punishment", open_library_work_key: key), verify: true)

          assert_equal [@crime, :ai], [match.record, match.decided_by]
          assert match.decision.verify
          assert_requested(:post, "#{BASE_URL}/resolve")
        end

        test "exclude: drops that record from every source" do
          key = identifiers(:crime_and_punishment_openlibrary).value
          stub_resolve(resolve_response(verdict: "accept", key: key, candidates: [ol_candidate(key: key, verdict: "accept", score: 0.95, record: work_record(key: key, title: "Crime and Punishment"))]))

          match = @finder.call(query: ImportQuery.new(title: "Crime and Punishment", open_library_work_key: key), verify: true, exclude: @crime)

          assert match.unmatched?
          assert_equal [], match.candidates.map(&:record).compact
        end

        test "exclude_ids keeps the listed books out of every source" do
          author = ::Books::Author.create!(name: "Excl Writer")
          kept = ::Books::Book.create!(title: "Exclusion Probe")
          dropped = ::Books::Book.create!(title: "Exclusion Probe")
          [kept, dropped].each { |book| ::Books::BookAuthor.create!(book: book, author: author, position: 1) }
          dropped.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780000009991", source: :legacy)
          SEARCH.stubs(:call).returns([hit(kept), hit(dropped)])
          finder = Finder.new(open_library_client: @finder.instance_variable_get(:@open_library_client), exclude_ids: Set[dropped.id])
          stub_ai({selected_index: 1, confidence: "high", reasoning: "Same.", same_entity_groups: []})

          match = finder.call(query: ImportQuery.new(title: "Exclusion Probe", author_names: ["Excl Writer"], isbn13: ["9780000009991"]), verify: true)

          assert_not_includes match.candidates.map(&:record), dropped
          assert_includes match.candidates.map(&:record), kept
          assert_not_equal dropped, match.record
          assert_not ::DuplicateCandidate.where(item_type: "Books::Book", item_a_id: dropped.id).or(::DuplicateCandidate.where(item_type: "Books::Book", item_b_id: dropped.id)).exists?
        end

        test "the subject is recorded on the decision" do
          subject = list_items(:music_albums_item)

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]), subject: subject)

          assert_equal subject, match.decision.subject
        end

        # ---- adaptations and guides are different books ------------------------

        def book_by(title, author_name, subtitle: nil)
          author = ::Books::Author.find_or_create_by!(name: author_name)
          book = ::Books::Book.create!(title: title, subtitle: subtitle)
          ::Books::BookAuthor.create!(book: book, author: author, position: 1)
          book
        end

        test "a graphic novel is never offered as the plain book it adapts, and the AI is not asked" do
          book_by("Watership Down", "Richard Adams")
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", subtitle: "The Graphic Novel", author_names: ["James Sturm"]))

          assert match.unmatched?
          assert_equal [], match.candidates.select(&:local?)
        end

        test "a plain query never matches the graphic-novel edition of the same title" do
          book_by("Watership Down", "Richard Adams", subtitle: "The Graphic Novel")
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", author_names: ["Richard Adams"]))

          assert match.unmatched?
        end

        test "a search hit that is an adaptation is dropped too" do
          adaptation = book_by("Hamlet", "William Shakespeare", subtitle: "Screenplay, Introduction And Film Diary")
          SEARCH.stubs(:call).returns([hit(adaptation)])
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Hamlet", author_names: ["William Shakespeare"]))

          assert match.unmatched?
        end

        test "an identifier-only query still reaches a holder whose title says graphic novel" do
          book = book_by("Watership Down", "Richard Adams", subtitle: "The Graphic Novel")
          book.identifiers.create!(identifier_type: :books_work_isbn13, value: "9780000000123", source: :goodreads_import)

          match = @finder.call(query: ImportQuery.new(title: nil, isbn13: ["9780000000123"]))

          assert_equal book, match.record
        end

        test "two graphic novels of the same title still match" do
          book = book_by("Watership Down", "Richard Adams", subtitle: "The Graphic Novel")

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", subtitle: "A Graphic Novel", author_names: ["Richard Adams"]))

          assert_equal book, match.record
        end

        test "a Goodreads-id hit is kept even when the titles carry different markers" do
          book = book_by("Watership Down", "Richard Adams", subtitle: "The Graphic Novel")
          book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: "777", source: :goodreads_import)

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", author_names: ["Richard Adams"], goodreads_id: ["777"]))

          assert_equal book, match.record
        end

        test "an external Open Library work that is an adaptation is dropped" do
          key = "OL99W"
          record = work_record(key: key, title: "Watership Down: The Graphic Novel", authors: ["James Sturm"])
          stub_resolve(resolve_response(verdict: "accept", key: key, candidates: [ol_candidate(key: key, verdict: "accept", score: 0.95, record: record)]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", author_names: ["Richard Adams"]))

          assert_equal [], match.candidates.select(&:external?)
        end

        test "an external Open Library work whose subtitle field says graphic novel is dropped" do
          key = "OL98W"
          record = work_record(key: key, title: "Watership Down", authors: ["James Sturm"]).merge("subtitle" => "The Graphic Novel")
          stub_resolve(resolve_response(verdict: "accept", key: key, candidates: [ol_candidate(key: key, verdict: "accept", score: 0.95, record: record)]))
          expect_no_ai

          match = @finder.call(query: ImportQuery.new(title: "Watership Down", author_names: ["Richard Adams"]))

          assert_equal [], match.candidates.select(&:external?)
        end

        test "the AI is told an adaptation is a different book" do
          assert_match(/adaptation.*different book/i, @finder.send(:domain_guidance))
        end

        # ---- the author list check ------------------------------------------------

        def translation_query(year: 1869)
          ImportQuery.new(title: "Guerra e pace", subtitle: "Un romanzo", author_names: ["Leo Tolstoy"], year: year)
        end

        # The finder's AI is shown the war_and_peace book and says "none of these".
        def ai_says_none
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Different book.", same_entity_groups: []})
        end

        test "the author list is asked when a rule found no candidates, with the query's title, subtitle, authors and year" do
          expect_no_ai
          expect_author_list(book: nil, with: {title: "Guerra e pace", subtitle: "Un romanzo", author_names: ["Leo Tolstoy"], year: 1869,
                                               exclude_ids: [], parent: nil})

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :rule], [match.outcome, match.decided_by]
        end

        test "the author list is asked when the finder's AI said none, and is not offered the books that AI was shown" do
          ai_says_none
          expect_author_list(book: nil, with: {title: "Guerra e pace", subtitle: "Un romanzo", author_names: ["Leo Tolstoy"], year: 1869,
                                               exclude_ids: [@war_and_peace.id], parent: nil})

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :ai], [match.outcome, match.decided_by]
        end

        test "the subject is the author list's parent" do
          subject = list_items(:music_albums_item)
          ::Services::Books::AuthorDuplicates::IncomingBook.expects(:call).with(has_entry(parent: subject)).returns(author_list_result(asked: false))

          @finder.call(query: translation_query, subject: subject)
        end

        test "the author list is not asked when the finder matched" do
          expect_no_author_list

          match = @finder.call(query: ImportQuery.new(title: "War and Peace", author_names: ["Leo Tolstoy"]))

          assert match.matched?
        end

        test "the author list is not asked after a fallback" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("AI unavailable")
          expect_no_author_list

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :fallback], [match.outcome, match.decided_by]
        end

        test "the author list is not asked on a verify call" do
          expect_no_author_list

          match = @finder.call(query: translation_query, verify: true)

          assert match.unmatched?
        end

        test "the record the caller excludes is never offered to the author list" do
          expect_author_list(book: nil, with: {title: "Guerra e pace", subtitle: "Un romanzo", author_names: ["Leo Tolstoy"], year: 1869,
                                               exclude_ids: [@war_and_peace.id], parent: nil})

          @finder.call(query: translation_query, exclude: @war_and_peace)
        end

        test "the books the finder was built to keep out are never offered to the author list" do
          finder = Finder.new(open_library: :none, exclude_ids: [@crime.id])
          expect_author_list(book: nil, with: {title: "Guerra e pace", subtitle: "Un romanzo", author_names: ["Leo Tolstoy"], year: 1869,
                                               exclude_ids: [@crime.id], parent: nil})

          finder.call(query: translation_query)
        end

        test "a high answer matches the book, as the AI, and the book is the one candidate" do
          stub_author_list(book: @war_and_peace, confidence: "high", chat: ai_chats(:ranking_chat))

          match = @finder.call(query: translation_query)

          assert_equal [:matched, @war_and_peace, :high, :ai], [match.outcome, match.record, match.confidence, match.decided_by]
          assert_not match.needs_review?
          assert_equal "Same work as a book we hold by this author: It is the Italian title of the novel.", match.reason
          assert_equal [@war_and_peace], match.candidates.map(&:record)
          assert_equal [[:author_list]], match.candidates.map(&:sources)
          row = match.decision
          assert_equal [1, ai_chats(:ranking_chat), false], [row.selected_index, row.ai_chat, row.needs_review]
          assert_equal [@war_and_peace.id, "ai", "high"], [row.record_id, row.decided_by, row.confidence]
          assert_equal "author_list", row.candidates.first["sources"].first
        end

        test "a high answer after the finder's AI said none replaces that decision and keeps the book among the candidates once" do
          ai_says_none
          stub_author_list(book: @crime, confidence: "high")

          match = @finder.call(query: translation_query(year: 1866))

          assert_equal [:matched, @crime, :ai], [match.outcome, match.record, match.decided_by]
          assert_equal [@war_and_peace, @crime], match.candidates.map(&:record)
          assert_equal 2, match.decision.selected_index
          assert_equal ai_chats(:ranking_chat), match.decision.ai_chat
        end

        test "a book already among the candidates is used, not added a second time" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Different book.", same_entity_groups: []})
          stub_author_list(book: @war_and_peace, confidence: "high")

          match = @finder.call(query: translation_query)

          assert_equal [@war_and_peace], match.candidates.map(&:record)
          assert_equal [[:opensearch, :author_list]], match.candidates.map(&:sources)
          assert_equal [:matched, 1], [match.outcome, match.decision.selected_index]
        end

        test "a high answer keeps the duplicate pairs the replaced decision carried" do
          ai_says_none
          pair = [@war_and_peace, @crime, :ai]
          ::DataImporters::AiSelection.any_instance.stubs(:call).returns(
            Decision.new(outcome: :unmatched, record: nil, confidence: :high, decided_by: :ai, reason: "none", duplicate_pairs: [pair])
          )
          stub_author_list(book: @war_and_peace, confidence: "high")

          assert_difference -> { ::DuplicateCandidate.count }, 1 do
            @finder.call(query: translation_query)
          end
        end

        %w[medium low].each do |confidence|
          test "a #{confidence} answer leaves the decision as it was and adds the book as a candidate" do
            expect_no_ai
            stub_author_list(asked: false)
            baseline = @finder.call(query: translation_query)

            stub_author_list(book: @war_and_peace, confidence: confidence)
            match = @finder.call(query: translation_query)

            fields = ->(m) { [m.outcome, m.confidence, m.decided_by, m.reason, m.decision.needs_review, m.record] }
            assert_equal fields.call(baseline), fields.call(match)
            assert_equal [@war_and_peace], match.candidates.map(&:record)
            assert_equal [[:author_list]], match.candidates.map(&:sources)
            evidence = match.candidates.first.evidence
            assert_equal [confidence, "It is the Italian title of the novel."], evidence.values_at(:author_list_confidence, :author_list_reason)
            assert_equal "War and Peace", evidence[:title]
            assert_equal [["author_list"], confidence], match.decision.candidates.first.values_at("sources")[0..0] + [match.decision.candidates.first.dig("evidence", "author_list_confidence")]
            assert_nil match.decision.selected_index
          end
        end

        test "a medium answer keeps the finder's AI answer and its chat" do
          ai_says_none
          stub_author_list(book: @crime, confidence: "medium")

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :ai, :high], [match.outcome, match.decided_by, match.confidence]
          assert_equal ai_chats(:general_chat), match.decision.ai_chat
          assert_equal [@war_and_peace, @crime], match.candidates.map(&:record)
        end

        test "a medium answer with no chat of the finder's keeps the author list's chat" do
          stub_author_list(book: @war_and_peace, confidence: "medium", chat: ai_chats(:ranking_chat))

          match = @finder.call(query: translation_query)

          assert_equal ai_chats(:ranking_chat), match.decision.ai_chat
        end

        test "an answer of none changes nothing and adds no candidate" do
          stub_author_list(book: nil, confidence: "high")
          baseline = @finder.call(query: translation_query)

          match = @finder.call(query: translation_query)

          assert_equal [baseline.outcome, baseline.reason, baseline.confidence], [match.outcome, match.reason, match.confidence]
          assert_equal [], match.candidates
        end

        test "a failed call is a fallback: unmatched, low, flagged" do
          stub_author_list(success: false)

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :low, :fallback, nil], [match.outcome, match.confidence, match.decided_by, match.record]
          assert match.needs_review?
          assert match.decision.needs_review
          assert_match(/author list check failed: boom/, match.reason)
        end

        test "an adaptation is never matched to its source" do
          dune = book_by("Dune", "Frank Herbert")
          stub_author_list(book: dune, confidence: "high")
          baseline_finder = Finder.new(open_library: :none)

          match = baseline_finder.call(query: ImportQuery.new(title: "Dune: The Graphic Novel", author_names: ["Frank Herbert"]))

          assert_equal [:unmatched, :rule], [match.outcome, match.decided_by]
          assert_equal [], match.candidates
          assert_nil match.record
        end

        test "a rule's accepted external survives a medium answer" do
          stub_resolve(resolve_response(verdict: "accept", key: "OL999W", candidates: [ol_candidate(key: "OL999W", verdict: "accept", score: 0.95, record: work_record(key: "OL999W", title: "Guerra e pace", authors: ["Leo Tolstoy"]))]))
          stub_author_list(book: @war_and_peace, confidence: "medium")

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :rule, :high], [match.outcome, match.decided_by, match.confidence]
          assert_equal "OL999W", match.external.external_key
          assert match.external.external_accepted?
          assert_includes match.candidates.map(&:record), @war_and_peace
        end

        test "a book that is already a candidate gains the author list's evidence and source, and is not added again" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Different book.", same_entity_groups: []})
          stub_author_list(book: @war_and_peace, confidence: "medium")

          match = @finder.call(query: translation_query)

          candidate = match.candidates.sole
          assert_equal [:opensearch, :author_list], candidate.sources
          assert_equal ["medium", "It is the Italian title of the novel."],
            candidate.evidence.values_at(:author_list_confidence, :author_list_reason)
          assert_nil candidate.evidence[:author_list_year_conflict]
          stored = match.decision.candidates.sole
          assert_equal ["opensearch", "author_list"], stored["sources"]
          assert_equal "medium", stored.dig("evidence", "author_list_confidence")
        end

        test "a book already a candidate that the author list names with a year conflict carries the conflict too" do
          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          stub_ai({selected_index: 0, confidence: "high", reasoning: "Different book.", same_entity_groups: []})
          stub_author_list(book: @war_and_peace, confidence: "high")

          match = @finder.call(query: translation_query(year: 1900))

          assert_equal :unmatched, match.outcome
          assert_equal true, match.candidates.sole.evidence[:author_list_year_conflict]
          assert_equal [:opensearch, :author_list], match.candidates.sole.sources
        end

        test "the year conflict is in the stored snapshot, not only in memory" do
          stub_author_list(book: @war_and_peace, confidence: "high")

          match = @finder.call(query: translation_query(year: 1872))

          assert_equal true, match.decision.reload.candidates.first.dig("evidence", "author_list_year_conflict")
        end

        test "a high answer after the finder's own answer keeps that answer's reason" do
          ai_says_none
          stub_author_list(book: @crime, confidence: "high")

          match = @finder.call(query: translation_query(year: 1866))

          assert_equal "#{Finder::AUTHOR_LIST_REASON} It is the Italian title of the novel. (the finder's own answer: Different book.)", match.reason
          assert_equal match.reason, match.decision.reason
        end

        test "a high answer after a rule decided has no suffix" do
          stub_author_list(book: @war_and_peace, confidence: "high")

          match = @finder.call(query: translation_query)

          assert_equal "#{Finder::AUTHOR_LIST_REASON} It is the Italian title of the novel.", match.reason
        end

        test "with the switch off the author list is never asked and the answer is the one it would be unasked" do
          expect_no_ai
          stub_author_list(asked: false)
          baseline = @finder.call(query: translation_query)
          Rails.application.config.x.author_duplicates.stubs(:import_check_enabled).returns(false)
          expect_no_author_list

          match = @finder.call(query: translation_query)

          fields = ->(m) { [m.outcome, m.confidence, m.decided_by, m.reason, m.decision.needs_review, m.record, m.ai_calls, m.candidates] }
          assert_equal fields.call(baseline), fields.call(match)
          assert_equal 0, match.ai_calls
        end

        test "a high answer for a book years away from the incoming year does not match, and says why on the candidate" do
          expect_no_ai
          stub_author_list(asked: false)
          baseline = @finder.call(query: translation_query(year: 1872))

          stub_author_list(book: @war_and_peace, confidence: "high")
          match = @finder.call(query: ImportQuery.new(title: "Guerra e pace", author_names: ["Leo Tolstoy"], year: 1872))

          fields = ->(m) { [m.outcome, m.confidence, m.decided_by, m.reason, m.decision.needs_review, m.record] }
          assert_equal fields.call(baseline), fields.call(match)
          assert_equal [@war_and_peace], match.candidates.map(&:record)
          assert_equal true, match.candidates.first.evidence[:author_list_year_conflict]
          assert_equal 1, match.ai_calls
        end

        test "a high answer exactly two years apart still matches, and the candidate carries no conflict" do
          stub_author_list(book: @war_and_peace, confidence: "high")

          match = @finder.call(query: ImportQuery.new(title: "Guerra e pace", author_names: ["Leo Tolstoy"], year: 1871))

          assert_equal [:matched, @war_and_peace], [match.outcome, match.record]
          assert_nil match.candidates.first.evidence[:author_list_year_conflict]
        end

        test "a year missing on either side never blocks a high answer" do
          stub_author_list(book: @war_and_peace, confidence: "high")
          assert @finder.call(query: ImportQuery.new(title: "Guerra e pace", author_names: ["Leo Tolstoy"])).matched?

          @war_and_peace.update_columns(first_published_year: nil)
          assert @finder.call(query: ImportQuery.new(title: "Guerra e pace", author_names: ["Leo Tolstoy"], year: 1990)).matched?
        end

        test "an author list call that raises is a fallback, and still a call" do
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).raises(RuntimeError, "OpenAI 429")

          match = @finder.call(query: translation_query)

          assert_equal [:unmatched, :low, :fallback, 1], [match.outcome, match.confidence, match.decided_by, match.ai_calls]
          assert_match(/author list check failed: .*OpenAI 429/, match.reason)
          assert match.decision.needs_review
        end

        test "a database failure in the author list call still raises" do
          ::Services::Books::AuthorDuplicates::IncomingBook.stubs(:call).raises(ActiveRecord::StatementInvalid, "gone")

          assert_raises(ActiveRecord::StatementInvalid) { @finder.call(query: translation_query) }
        end

        %w[medium low].each do |earlier|
          test "a high answer after the finder's own #{earlier} none is recorded at medium, so it stays flagged" do
            SEARCH.stubs(:call).returns([hit(@war_and_peace)])
            stub_ai({selected_index: 0, confidence: earlier, reasoning: "Probably different.", same_entity_groups: []})
            stub_author_list(book: @crime, confidence: "high")

            match = @finder.call(query: translation_query(year: 1866))

            assert_equal [:matched, @crime, :medium, :ai], [match.outcome, match.record, match.confidence, match.decided_by]
            assert match.needs_review?
            assert match.decision.needs_review
          end
        end

        test "the match counts the AI calls it made" do
          expect_no_ai
          stub_author_list(asked: false)
          assert_equal 0, @finder.call(query: translation_query).ai_calls

          stub_author_list(book: nil)
          assert_equal 1, @finder.call(query: translation_query).ai_calls

          ai_says_none
          assert_equal 2, @finder.call(query: translation_query).ai_calls

          stub_author_list(asked: false)
          assert_equal 1, @finder.call(query: translation_query).ai_calls
        end

        test "a failed author list call and a failed finder AI call are still calls" do
          stub_author_list(success: false)
          assert_equal 1, @finder.call(query: translation_query).ai_calls

          SEARCH.stubs(:call).returns([hit(@war_and_peace)])
          ::Services::Ai::Tasks::Matching::SelectCandidateTask.stubs(:new).raises("AI unavailable")
          assert_equal 1, @finder.call(query: translation_query).ai_calls
        end

        # ---- summarize ----------------------------------------------------------

        test "summarize returns the evidence the audit pages show for a local book" do
          book = books_books(:war_and_peace)
          summary = Finder.new.summarize(book)

          assert_equal "War and Peace", summary[:title]
          assert_equal ["Leo Tolstoy"], summary[:creators]
          assert_equal 1869, summary[:year]
          assert_equal book.list_items.count, summary[:list_count]
          assert_includes summary[:identifiers], {type: "books_work_isbn13", value: identifiers(:war_and_peace_isbn13).value}
          assert_equal "standalone", summary[:book_kind]
          assert_equal ["Voyna i mir"], summary[:alternate_titles]
          assert summary.key?(:ranked_position)
        end

        test "open_library mode chooses which Open Library sources run" do
          query = ImportQuery.new(title: "Dune", author_names: ["Frank Herbert"])
          names = ->(mode) { Finder.new(open_library: mode).send(:candidate_sources, query).map(&:name) }

          assert_equal %i[identifier exact opensearch open_library], Finder.new.send(:candidate_sources, query).map(&:name)
          assert_equal %i[identifier exact opensearch open_library_identifier], names.call(:identifiers)
          assert_equal %i[identifier exact opensearch open_library_identifier open_library], names.call(:all)
          assert_raises(ArgumentError) { Finder.new(open_library: :sometimes) }
        end
      end
    end
  end
end
