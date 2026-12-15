require "test_helper"

module Services
  module Books
    module Origin
      class CodexPromptTest < ActiveSupport::TestCase
        setup do
          @two = books_books(:war_and_peace)
          @none = books_books(:got)
          @one = books_books(:of_mice_and_men)
          ::Books::BookCountry.where(book: @none).destroy_all
          ::Books::BookCountry.create!(book: @two, country: books_countries(:japanese))
          @result = CodexPrompt.call
          @prompt = @result.data[:prompt]
        end

        test "includes the origin rules verbatim and the home nation convention" do
          assert @result.success?
          assert_includes @prompt, Services::Ai::Tasks::Books::BookOriginTask::RULES
          assert_includes @prompt, CodexPrompt::HOME_NATIONS
          assert_match(/never.*English.*Northern Irish/i, CodexPrompt::HOME_NATIONS)
        end

        test "names both tools" do
          assert_includes @prompt, "get_admin_book"
          assert_includes @prompt, "set_book_origin"
        end

        test "lists every country in name order plus Unknown and Multiple once each" do
          ::Books::Country.create!(name: "Mulitple", slug: "mulitple")
          ::Books::Country.create!(name: "Mixed", slug: "mixed")
          ::Books::Country.create!(name: "Multiple", slug: "multiple")
          prompt = CodexPrompt.call.data[:prompt]
          names = ::Books::Country.where.not(slug: %w[unknown multiple mulitple mixed]).order(:name).pluck(:name)
          names += %w[Multiple Unknown]
          lines = prompt.lines.map(&:chomp)
          names.each { |n| assert_includes lines, n }
          assert_equal 1, lines.count("Unknown")
          assert_equal 1, lines.count("Multiple")
          refute_includes lines, "Mulitple"
          refute_includes lines, "Mixed"
          db_order = ::Books::Country.where.not(slug: %w[unknown multiple mulitple mixed]).order(:name).pluck(:name)
          assert_equal db_order, lines.select { |l| db_order.include?(l) }.uniq
        end

        test "lists books with several origins, not one or none" do
          ids = @result.data[:book_ids]
          assert_includes ids, @two.id
          refute_includes ids, @none.id
          refute_includes ids, @one.id
          assert_equal ids.sort, ids
          assert_includes @prompt, @two.id.to_s
        end

        test "extra ids add books that exist and drop ones that do not" do
          missing = ::Books::Book.maximum(:id) + 1000
          ids = CodexPrompt.call(extra_ids: [@none.id, @two.id, missing]).data[:book_ids]
          assert_includes ids, @none.id
          refute_includes ids, missing
          assert_equal 1, ids.count(@two.id)
          assert_equal ids.sort, ids
        end

        test "parse_ids handles spaces, blanks and newlines" do
          assert_equal [1, 2, 3, 4], CodexPrompt.parse_ids(" 1, 2\n3 ,,\n\n4 ")
          assert_equal [], CodexPrompt.parse_ids("")
          assert_equal [], CodexPrompt.parse_ids(nil)
        end

        test "parse_ids rejects non-numeric tokens by name" do
          error = assert_raises(ArgumentError) { CodexPrompt.parse_ids("1,12abc,x") }
          assert_includes error.message, "12abc"
          assert_includes error.message, "x"
        end
      end
    end
  end
end
