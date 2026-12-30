require "test_helper"

module Api
  module V1
    module Admin
      class OpenLibraryResourceTest < ActiveSupport::TestCase
        def work
          ::Books::OpenLibrary::Work.from_record({"key" => {"key" => "OL1W"}, "title" => "T",
            "authors" => [{"key" => {"key" => "OL1A"}, "name" => "A"}],
            "redirected_from" => [{"key" => "OL2W"}]}, source_version: {"dump_date" => "2026-11-30"})
        end

        def edition(work_key:)
          ::Books::OpenLibrary::EditionDetail.from_response(
            "data" => {"key" => {"key" => "OL1M"}, "work" => work_key && {"key" => work_key}, "isbn13" => ["978"]},
            "source_version" => {"dump_date" => "2026-11-30"}
          )
        end

        def author
          ::Books::OpenLibrary::Author.from_record({"key" => {"key" => "OL1A"}, "name" => "A"}, source_version: nil)
        end

        test ".work" do
          row = OpenLibraryResource.work(work)

          assert_equal %i[type key url title subtitle description authors subjects year_evidence popularity redirected_from], row.keys
          assert_equal ["work", "https://openlibrary.org/works/OL1W", ["OL2W"]], row.values_at(:type, :url, :redirected_from)
          assert_equal [{key: "OL1A", name: "A", url: "https://openlibrary.org/authors/OL1A"}], row[:authors]
        end

        test ".edition" do
          row = OpenLibraryResource.edition(edition(work_key: "OL1W"))

          assert_equal %i[type key url work title subtitle publish_year publish_date_raw language_code page_count publisher
            physical_format edition_name series isbn13 isbn10 oclc lccn asin goodreads redirected_from], row.keys
          assert_equal ["edition", "https://openlibrary.org/books/OL1M", ["978"]], row.values_at(:type, :url, :isbn13)
          assert_equal({key: "OL1W", url: "https://openlibrary.org/works/OL1W"}, row[:work])
        end

        test ".edition has a nil work when the edition links to none" do
          assert_nil OpenLibraryResource.edition(edition(work_key: nil))[:work]
        end

        test ".listed_edition" do
          value = ::Books::OpenLibrary::Edition.from_record({"key" => {"key" => "OL1M"}, "title" => "T", "isbn13" => ["978"]})
          row = OpenLibraryResource.listed_edition(value)

          assert_equal %i[key url title subtitle publish_year publish_date_raw language_code page_count publisher
            physical_format edition_name series isbn13 isbn10 oclc lccn asin goodreads], row.keys
          assert_equal ["OL1M", "https://openlibrary.org/books/OL1M", "T", ["978"]], row.values_at(:key, :url, :title, :isbn13)
        end

        test ".shelf_entry" do
          entry = ::Books::OpenLibrary::ShelfEntry.from_record({"key" => {"key" => "OL1W"}, "title" => "T",
            "readinglog_count" => 9, "edition_count" => 4, "ratings_count" => 2, "declared_year" => 1895})

          assert_equal({key: "OL1W", url: "https://openlibrary.org/works/OL1W", title: "T", readinglog_count: 9,
                        edition_count: 4, ratings_count: 2, declared_year: 1895}, OpenLibraryResource.shelf_entry(entry))
        end

        test ".author" do
          row = OpenLibraryResource.author(author)

          assert_equal %i[type key url name alternate_names birth_year death_year redirected_from], row.keys
          assert_equal ["author", "https://openlibrary.org/authors/OL1A"], row.values_at(:type, :url)
        end

        test ".identifier_hit" do
          hit = ::Books::OpenLibrary::IdentifierHit.from_record({"work" => {"key" => "OL1W", "source" => "openlibrary"},
            "redirected_from" => [{"key" => "OL2W"}], "editions" => [{"key" => "OL1M"}], "id_type" => "oclc", "value" => "7"})

          assert_equal({work: {key: "OL1W", url: "https://openlibrary.org/works/OL1W"}, redirected_from: ["OL2W"],
                        editions: [{key: "OL1M", url: "https://openlibrary.org/books/OL1M"}], id_type: "oclc", value: "7"},
            OpenLibraryResource.identifier_hit(hit))
        end

        test ".dump_date" do
          assert_equal "2026-11-30", OpenLibraryResource.dump_date({dump_date: "2026-11-30"})
          assert_nil OpenLibraryResource.dump_date(nil)
        end
      end
    end
  end
end
