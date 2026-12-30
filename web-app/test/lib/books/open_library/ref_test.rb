# frozen_string_literal: true

require "test_helper"

module Books
  module OpenLibrary
    class RefTest < ActiveSupport::TestCase
      PARSES = {
        "OL45804W" => [:work, "OL45804W"],
        "OL7353617M" => [:edition, "OL7353617M"],
        "OL23919A" => [:author, "OL23919A"],
        " ol45804w " => [:work, "OL45804W"],
        "/works/OL45804W" => [:work, "OL45804W"],
        "/books/OL7353617M/Fantastic_Mr._Fox" => [:edition, "OL7353617M"],
        "https://openlibrary.org/works/OL45804W" => [:work, "OL45804W"],
        "http://www.OpenLibrary.org/authors/OL23919A/Roald_Dahl" => [:author, "OL23919A"],
        "https://openlibrary.org/works/OL45804W.json" => [:work, "OL45804W"],
        "https://openlibrary.org/works/OL45804W/editions.json" => [:work, "OL45804W"],
        "https://openlibrary.org/works/OL45804W/Fantastic_Mr_Fox?edition=key%3A/books/OL7353617M#x" => [:work, "OL45804W"],
        "https://openlibrary.org/isbn/9780140328721" => [:isbn, "9780140328721"],
        "https://openlibrary.org/isbn/0-14-032872-X.json" => [:isbn, "0-14-032872-X"],
        "/works/OL45804W?edition=x" => [:work, "OL45804W"],
        "HTTPS://openlibrary.org/works/OL45804W" => [:work, "OL45804W"],
        "https://openlibrary.org/books/OL7353617M.rdf" => [:edition, "OL7353617M"],
        "https://openlibrary.org./works/OL45804W" => [:work, "OL45804W"],
        "https://openlibrary%2Eorg/works/OL45804W" => [:work, "OL45804W"],
        "https://openlibrary。org/works/OL45804W" => [:work, "OL45804W"]
      }.freeze

      INVALID = [
        nil, "", "   ", "OL45804", "OL45804X", "45804W", "War and Peace",
        "/works/OL7353617M", # kind and key disagree
        "https://openlibrary.org/search?q=dahl", "https://openlibrary.org/",
        "https://openlibrary.org.example.com/works/OL45804W", # look-alike host
        "https://notopenlibrary.org/works/OL45804W",
        "https://covers.openlibrary.org/b/id/1-S.jpg",
        "https://www.goodreads.com/book/show/OL45804W",
        "ftp://openlibrary.org/works/OL45804W",
        "//evil.com/works/OL1W",
        "https://openlibrary.org:abc/works/OL45804W",
        "OL45804W\nfoo",
        "OL45804WX"
      ].freeze

      test "parses keys, paths and openlibrary.org URLs" do
        PARSES.each do |text, (kind, key)|
          ref = Ref.parse(text)
          assert_equal [kind, key], [ref.kind, ref.key], text
        end
      end

      test "refuses what is not an Open Library work, edition, author or isbn reference" do
        INVALID.each { |text| assert_raises(Ref::Invalid, text.inspect) { Ref.parse(text) } }
      end

      test "text that is not valid UTF-8 is refused like any other unreadable text" do
        text = "OL1W\xFF".dup.force_encoding("UTF-8")
        refute text.valid_encoding?

        assert_raises(Ref::Invalid) { Ref.parse(text) }
      end

      test "host? is true only for openlibrary.org and www, in any case" do
        assert Ref.host?("openlibrary.org")
        assert Ref.host?("WWW.OpenLibrary.ORG")
        assert Ref.host?("openlibrary.org.")
        refute Ref.host?("covers.openlibrary.org.")
        %w[covers.openlibrary.org blog.openlibrary.org openlibrary.org.example.com notopenlibrary.org].each { |h| refute Ref.host?(h), h }
        refute Ref.host?(nil)
      end

      test "builds the canonical page URL" do
        assert_equal "https://openlibrary.org/works/OL45804W", Ref.url(:work, "OL45804W")
        assert_equal "https://openlibrary.org/books/OL7353617M", Ref.parse("OL7353617M").url
        assert_equal "https://openlibrary.org/authors/OL23919A", Ref.url(:author, "OL23919A")
        assert_nil Ref.parse("https://openlibrary.org/isbn/9780140328721").url
      end
    end
  end
end
