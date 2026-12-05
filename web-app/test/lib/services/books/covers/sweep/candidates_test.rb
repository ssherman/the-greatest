require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class CandidatesTest < ActiveSupport::TestCase
          setup do
            @config = ::Books::RankingConfiguration.default_primary
          end

          def book(title, enriched: true, count: 0, **attrs)
            ::Books::Book.create!(title: title, amazon_enriched_at: enriched ? Time.current : nil, user_list_users_count: count, **attrs)
          end

          def rank!(book, rank)
            RankedItem.create!(item: book, ranking_configuration: @config, rank: rank, score: 1)
          end

          def add_image(parent, width, source: "amazon")
            data = Vips::Image.black(width, width * 3 / 2).write_to_buffer(".jpg")
            image = parent.images.build(primary: true, metadata: {"source" => source})
            image.file.attach(io: StringIO.new(data), filename: "c.jpg", content_type: "image/jpeg",
              metadata: {"width" => width, "height" => width * 3 / 2, "identified" => true, "analyzed" => true})
            image.save!
            image
          end

          def sweep_row!(book, provider: "sweep", at: Time.current, reason: "x")
            Ledger.record(book: book, mode: :sourced, provider: provider, outcome: :nothing_to_apply, reason: reason).tap do |row|
              row.update_columns(created_at: at, updated_at: at)
            end
          end

          def goodreads_id!(book, value)
            book.identifiers.create!(identifier_type: :books_work_goodreads_id, value: value)
          end

          def edition_for(book)
            book.editions.create!(title: "ed", book_binding: :paperback, language: languages(:english), metadata: {})
          end

          def ids = Candidates.ids(limit: 1000)

          test "a ranked book with no cover and Amazon enrichment is a candidate" do
            b = book("Ranked Bare")
            rank!(b, 5)

            assert_includes ids, b.id
            assert Candidates.eligible?(b)
          end

          test "a book Amazon has not enriched is not a candidate" do
            b = book("Not Enriched", enriched: false)
            rank!(b, 5)

            assert_not_includes ids, b.id
            assert_not Candidates.eligible?(b)
          end

          test "a 300px cover is not a candidate and a 120px amazon cover is" do
            good = book("Good Cover")
            small = book("Small Cover")
            [good, small].each { |b| rank!(b, 7) }
            add_image(good, 300)
            add_image(small, 120)

            assert_not_includes ids, good.id
            assert_includes ids, small.id
            assert_equal [false, true], [Candidates.eligible?(good), Candidates.eligible?(small)]
          end

          test "a provisional or untitled book is not a candidate" do
            provisional = book("Provisional", provisional: true)
            untitled = ::Books::Book.new(title: " ", amazon_enriched_at: Time.current)
            untitled.save!(validate: false)
            [provisional, untitled].each { |b| rank!(b, 9) }

            assert_not_includes ids, provisional.id
            assert_not_includes ids, untitled.id
            assert_equal [false, false], [Candidates.eligible?(provisional), Candidates.eligible?(untitled)]
          end

          test "ranked books come first by rank, then unranked by list count then id; zero-count unranked left out" do
            second = book("Second")
            first = book("First")
            many = book("Many", count: 9)
            few_a = book("Few A", count: 2)
            few_b = book("Few B", count: 2)
            none = book("None", count: 0)
            rank!(second, 20)
            rank!(first, 10)

            mine = [first, second, many, few_a, few_b, none].map(&:id)
            assert_equal [first.id, second.id, many.id, few_a.id, few_b.id], ids.select { |i| mine.include?(i) }
            assert_not Candidates.eligible?(none)
            assert Candidates.eligible?(many)
          end

          test "limit and exclude" do
            a = book("A")
            b = book("B")
            rank!(a, 1)
            rank!(b, 2)

            assert_equal [a.id], Candidates.ids(limit: 1)
            assert_not_includes Candidates.ids(limit: 1000, exclude: [a.id]), a.id
            assert_includes Candidates.ids(limit: 1000, exclude: [a.id]), b.id
          end

          test "a book with a sweep row is not a candidate" do
            b = book("Swept")
            rank!(b, 3)
            sweep_row!(b)

            assert_not_includes ids, b.id
            assert_not Candidates.eligible?(b)
          end

          test "a book whose latest sweep row is download_failed is a candidate again after 7 days" do
            b = book("Download Failed")
            rank!(b, 3)
            sweep_row!(b, reason: "download_failed")

            travel(6.days) do
              assert_not_includes ids, b.id
              assert_not Candidates.eligible?(b)
            end
            travel(8.days) do
              assert_includes ids, b.id
              assert Candidates.eligible?(b)
            end
          end

          test "an applied row with reason download_failed re-opens the book after 7 days" do
            b = book("Applied Then Failed")
            rank!(b, 3)
            Ledger.record(book: b, mode: :sourced, provider: "sweep", outcome: :applied, reason: "download_failed").tap do |row|
              row.update_columns(created_at: 8.days.ago, updated_at: 8.days.ago)
            end

            assert_includes ids, b.id
            assert Candidates.eligible?(b)
          end

          test "only the latest sweep row counts for the download_failed retry" do
            b = book("Failed Then Done")
            rank!(b, 3)
            sweep_row!(b, reason: "download_failed", at: 20.days.ago)
            sweep_row!(b, reason: "goodreads_no_cover", at: 10.days.ago)

            assert_not_includes ids, b.id
          end

          test "a ledger row from the agent provider is not a sweep row" do
            b = book("Agent Tried")
            rank!(b, 3)
            sweep_row!(b, provider: "agent")

            assert_includes ids, b.id
            assert Candidates.eligible?(b)
          end

          test "a newer edition image makes a swept book a candidate again" do
            b = book("Edition Arrives")
            rank!(b, 3)
            sweep_row!(b, at: 2.days.ago)
            add_image(edition_for(b), 300)

            assert_includes ids, b.id
            assert Candidates.eligible?(b)
          end

          test "an edition image older than the sweep row does not" do
            b = book("Edition Before")
            rank!(b, 3)
            add_image(edition_for(b), 300).update_columns(created_at: 3.days.ago)
            sweep_row!(b, at: 1.day.ago)

            assert_not_includes ids, b.id
          end

          test "a Goodreads page row updated after the sweep row makes the book a candidate again" do
            b = book("Page Arrives")
            rank!(b, 3)
            goodreads_id!(b, "4242").update_columns(created_at: 5.days.ago)
            sweep_row!(b, at: 2.days.ago)
            assert_not_includes ids, b.id

            page = ::Books::GoodreadsPage.create!(goodreads_book_id: 4242, outcome: :found, fetched_at: Time.current)
            assert_includes ids, b.id
            assert Candidates.eligible?(b)

            page.update_columns(updated_at: 3.days.ago)
            assert_not_includes ids, b.id
          end

          test "a Goodreads id identifier newer than the sweep row makes the book a candidate again" do
            b = book("Identifier Arrives")
            rank!(b, 3)
            sweep_row!(b, at: 2.days.ago)
            goodreads_id!(b, "777")

            assert_includes ids, b.id
            assert Candidates.eligible?(b)
          end

          test "a Goodreads id that is not a number does not break the query" do
            b = book("Slug Id")
            rank!(b, 3)
            goodreads_id!(b, "32076670-ball-lightning").update_columns(created_at: 5.days.ago)
            goodreads_id!(b, "99999999999999999999999").update_columns(created_at: 5.days.ago)
            sweep_row!(b, at: 2.days.ago)

            assert_not_includes ids, b.id
          end
        end
      end
    end
  end
end
