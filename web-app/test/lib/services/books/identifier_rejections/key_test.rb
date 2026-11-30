require "test_helper"

module Services
  module Books
    module IdentifierRejections
      class KeyTest < ActiveSupport::TestCase
        test "every ISBN form of one publication shares a key" do
          key = ["isbn", "9780544273443"]
          assert_equal key, Key.call("books_work_isbn13", "9780544273443")
          assert_equal key, Key.call("books_edition_isbn10", "0544273443")
          assert_equal key, Key.call("books_edition_ean13", "9780544273443")
          assert_equal key, Key.call("books_edition_asin", "0544273443")
          assert_equal key, Key.call("books_work_isbn10", "054427344-3")
        end

        test "a B0 ASIN is its own family, upcased" do
          assert_equal ["asin", "B07SSCLDVF"], Key.call("books_work_asin", "b07sscldvf")
        end

        test "a 979 ISBN-13 keys as isbn and covers its EAN twin" do
          assert_equal ["isbn", "9791032305690"], Key.call("books_edition_ean13", "9791032305690")
          assert_equal Key.call("books_edition_ean13", "9791032305690"), Key.call("books_work_isbn13", "9791032305690")
        end

        test "an EAN-13 that is not an ISBN is family ean13" do
          assert_equal ["ean13", "4006381333931"], Key.call("books_edition_ean13", "4006381333931")
        end

        test "a bad-checksum ISBN still keys, on its cleaned value" do
          assert_equal ["isbn", "054427344X"], Key.call("books_work_isbn10", "054427344x")
        end

        test "work and edition types of one identity share a family" do
          assert_equal ["goodreads", "33"], Key.call("books_edition_goodreads_id", "33")
          assert_equal ["goodreads", "33"], Key.call("books_work_goodreads_id", " 33 ")
          assert_equal ["openlibrary_work", "OL27448W"], Key.call("books_work_openlibrary_duplicate_id", "OL27448W")
          assert_equal ["openlibrary_work", "OL27448W"], Key.call("books_work_openlibrary_id", "OL27448W")
          assert_equal ["openlibrary_edition", "OL1M"], Key.call("books_edition_openlibrary_id", "OL1M")
          assert_equal ["oclc", "12345"], Key.call("books_edition_oclc_number", "12345")
          assert_equal ["oclc", "12345"], Key.call("books_work_oclc_id", "12345")
          assert_equal ["wikidata", "Q42"], Key.call("books_work_wikidata_qid", "q42")
          assert_equal ["librarything", "9"], Key.call("books_work_librarything_id", "9")
          assert_equal ["google", "abc"], Key.call("books_edition_google_id", "abc")
          assert_equal ["bookshop", "x"], Key.call("books_edition_bookshop_org_id", "x")
        end

        test "author types have no key" do
          assert_nil Key.call("books_author_viaf", "96987389")
        end

        test "equivalent_pairs lists every form for an ISBN" do
          pairs = Key.equivalent_pairs("books_edition_isbn10", "0544273443")
          assert_includes pairs, ["books_work_isbn13", "9780544273443"]
          assert_includes pairs, ["books_edition_isbn13", "9780544273443"]
          assert_includes pairs, ["books_edition_ean13", "9780544273443"]
          assert_includes pairs, ["books_work_ean13", "9780544273443"]
          assert_includes pairs, ["books_work_isbn10", "0544273443"]
          assert_includes pairs, ["books_edition_isbn10", "0544273443"]
          assert_includes pairs, ["books_work_asin", "0544273443"]
          assert_includes pairs, ["books_edition_asin", "0544273443"]
        end

        test "equivalent_pairs for a 979 ISBN has no ISBN-10 or ASIN forms" do
          pairs = Key.equivalent_pairs("books_edition_ean13", "9791032305690")
          assert_includes pairs, ["books_work_isbn13", "9791032305690"]
          assert_empty pairs.select { |type, _| type.end_with?("isbn10", "asin") }
        end

        test "equivalent_pairs for other families lists work and edition types" do
          assert_equal [["books_work_goodreads_id", "33"], ["books_edition_goodreads_id", "33"]],
            Key.equivalent_pairs("books_edition_goodreads_id", "33")
          assert_equal [["books_work_openlibrary_id", "OL1W"], ["books_work_openlibrary_duplicate_id", "OL1W"]],
            Key.equivalent_pairs("books_work_openlibrary_duplicate_id", "OL1W")
        end

        test "equivalent_pairs is empty for author types" do
          assert_equal [], Key.equivalent_pairs("books_author_viaf", "1")
        end

        test "types_for isbn covers the four work and four edition types" do
          types = Key.types_for("isbn")
          %w[isbn13 isbn10 ean13 asin].each do |suffix|
            assert_includes types, "books_work_#{suffix}"
            assert_includes types, "books_edition_#{suffix}"
          end
        end

        test "types_for other families" do
          assert_includes Key.types_for("ean13"), "books_edition_isbn13"
          assert_equal %w[books_work_asin books_edition_asin], Key.types_for("asin")
          assert_equal %w[books_work_goodreads_id books_edition_goodreads_id], Key.types_for("goodreads")
        end

        test "unnormalised spellings key the same as the clean ISBN" do
          clean = Key.call("books_work_isbn10", "0544273443")
          assert_equal clean, Key.call("books_work_isbn10", "054427344-3")
          assert_equal clean, Key.call("books_edition_asin", " 0544273443 ")
          # 054427344x fails its checksum, so a lowercase x is shown on a valid X ISBN
          x_key = Key.call("books_work_isbn10", "080442957X")
          assert_equal ["isbn", "9780804429573"], x_key
          assert_equal x_key, Key.call("books_work_isbn10", "080442957x")
          assert_equal x_key, Key.call("books_work_isbn10", "0-8044-2957-x")
        end

        test "the same value keys identically from isbn and ean types" do
          ["4006381333931", "9780544273444", "9791032305691", "054427344X", "12345"].each do |value|
            assert_equal Key.call("books_work_isbn13", value), Key.call("books_edition_ean13", value), value
            assert_equal Key.call("books_edition_isbn10", value), Key.call("books_work_ean13", value), value
          end
          assert_equal ["ean13", "4006381333931"], Key.call("books_work_isbn13", "4006381333931")
          assert_equal ["isbn", "9780544273444"], Key.call("books_work_ean13", "9780544273444")
        end
      end
    end
  end
end
