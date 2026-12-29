require "test_helper"

module Services
  module Books
    class AdminUpdateTest < ActiveSupport::TestCase
      setup do
        @book = books_books(:war_and_peace)
        @user = users(:admin_user)
      end

      def call(attrs, **opts)
        AdminUpdate.call(book: @book, attrs: attrs, user: @user, via: "api", **opts)
      end

      test "sets word_count and page_range and re-derives the length" do
        result = call({"word_count" => 216_000, "page_range" => " 400 "})
        assert result.success?
        @book.reload
        assert_equal [216_000, "400", "moderate"], [@book.word_count, @book.page_range, @book.book_length]
        assert_equal %w[page_range word_count].sort, result.data[:changed].sort
      end

      test "a numeric string word_count from the edit form is accepted" do
        assert call({"word_count" => "216000"}).success?
        assert_equal 216_000, @book.reload.word_count
      end

      test "refuses a changed page_range that is not a number or range and writes nothing" do
        @book.update!(page_range: "300")
        result = call({"page_range" => "about 300", "title" => "Changed"})
        refute result.success?
        assert_equal ["Page range must be a number or a range, e.g. 300 or 250-350"], result.errors
        assert_equal ["300", "War and Peace"], [@book.reload.page_range, @book.title]
      end

      test "refuses a changed word_count of zero, a negative, a non-number or one past the column" do
        [0, -5, "lots", 2_147_483_648].each do |bad|
          result = call({"word_count" => bad})
          refute result.success?, bad.inspect
          assert_equal ["Word count must be a whole number greater than 0"], result.errors
        end
      end

      test "an unchanged legacy page_range does not block saving another field" do
        @book.update_columns(page_range: "224 pages")
        assert call({"page_range" => "224 pages", "title" => "Renamed"}).success?
      end

      test "an unchanged non-positive word_count does not block saving another field" do
        @book.update_columns(word_count: 0)
        assert call({"word_count" => "0", "title" => "Renamed"}).success?
      end

      test "an unchanged negative word_count does not block saving another field" do
        @book.update_columns(word_count: -5)
        assert call({"word_count" => "-5", "title" => "Renamed"}).success?
      end

      test "clearing word_count records a cleared field and enrichment then leaves it blank" do
        @book.update!(word_count: 286_000)
        assert call({"word_count" => nil}).success?
        assert @book.cleared_fields.exists?(field_name: "word_count")

        facts = {word_count: {value: 300_000, confidence: "high"}}
        Services::Books::ApplyBookFacts.call(book: @book, facts: facts, citations: [], description: nil)
        assert_nil @book.reload.word_count
      end

      test "present to blank writes a row stamped with the user and via" do
        @book.update!(first_published_year: 1950)
        result = call({"first_published_year" => nil})

        assert result.success?
        assert_includes result.data[:changed], "first_published_year"
        row = @book.cleared_fields.find_by!(field_name: "first_published_year")
        assert_equal [@user, "api"], [row.cleared_by, row.cleared_via]
      end

      test "a blank string counts as blank" do
        @book.update!(subtitle: "Sub")
        call({"subtitle" => "  "})

        assert @book.cleared_fields.exists?(field_name: "subtitle")
      end

      test "blank to value deletes the row" do
        @book.cleared_fields.create!(field_name: "subtitle", cleared_via: :api)
        @book.update!(subtitle: nil)

        call({"subtitle" => "Back"})

        refute @book.cleared_fields.exists?(field_name: "subtitle")
      end

      test "blank to blank writes no row without explicit_nulls and one with it" do
        @book.update!(subtitle: nil)

        call({"subtitle" => nil})
        refute @book.cleared_fields.exists?(field_name: "subtitle")

        call({"subtitle" => nil}, explicit_nulls: ["subtitle"])
        assert @book.cleared_fields.exists?(field_name: "subtitle")
      end

      test "clearing again leaves the existing row as it was" do
        @book.update!(subtitle: nil)
        row = @book.cleared_fields.create!(field_name: "subtitle", cleared_via: :admin_ui)

        call({"subtitle" => nil}, explicit_nulls: ["subtitle"])

        assert_equal ["admin_ui", 1], [row.reload.cleared_via, @book.cleared_fields.count]
      end

      test "a changed non-blank book field is recorded as set by a person" do
        result = call({first_published_year: 1967})

        assert result.success?
        row = @book.human_set_fields.find_by!(field_name: "first_published_year")
        assert_equal [@user.id, "api"], [row.set_by_id, row.set_via]
      end

      test "saving an unchanged field records nothing" do
        call({first_published_year: @book.first_published_year, title: @book.title})

        assert_equal 0, @book.human_set_fields.count
      end

      test "the API cannot clear a year before 1900, and nothing else in the call is written" do
        [1869, -1400, 1899].each do |year|
          @book.update!(first_published_year: year)

          result = call({"first_published_year" => nil, "subtitle" => "Changed"}, explicit_nulls: ["first_published_year"])

          refute result.success?, year.to_s
          assert_equal :invalid, result.data[:code]
          assert_match(/best estimate/, result.errors.first)
          assert_equal [year, nil, 0], [@book.reload.first_published_year, @book.subtitle, @book.cleared_fields.count]
        end
      end

      test "the API can clear a year from 1900 on" do
        @book.update!(first_published_year: 1900)

        assert call({"first_published_year" => nil}).success?
        assert_nil @book.reload.first_published_year
      end

      test "a person can clear an old year on the edit page" do
        result = AdminUpdate.call(book: @book, attrs: {"first_published_year" => nil}, user: @user, via: :admin_ui)

        assert result.success?
        assert_nil @book.reload.first_published_year
      end

      test "clearing a field removes its set row and records the clear" do
        @book.update!(first_published_year: 1950)
        @book.human_set_fields.create!(field_name: "first_published_year", set_via: :admin_ui)

        call({first_published_year: nil})

        assert_equal 0, @book.human_set_fields.count
        assert @book.cleared_fields.exists?(field_name: "first_published_year")
      end

      test "a field outside the settable list records no set row" do
        call({sort_title: "Zed"})

        assert_equal 0, @book.human_set_fields.count
      end

      test "a non-clearable field blanked writes no row" do
        call({"sort_title" => nil})

        assert_equal 0, @book.cleared_fields.count
      end

      test "a partial attrs leaves other fields and alternate titles alone" do
        @book.update!(original_language: nil)
        @book.cleared_fields.create!(field_name: "original_language_id", cleared_via: :api)
        title = @book.title

        call({"subtitle" => "Sub"})

        @book.reload
        assert_equal [title, 1869, ["Voyna i mir"]], [@book.title, @book.first_published_year, @book.alternate_titles]
        assert_equal ["original_language_id"], @book.cleared_fields.pluck(:field_name)
      end

      test "a validation failure writes nothing" do
        result = call({"title" => "", "first_published_year" => nil, "alternate_titles" => ["X"]})

        refute result.success?
        assert_equal :invalid, result.data[:code]
        assert_not_empty result.errors
        @book.reload
        assert_equal [1869, ["Voyna i mir"], 0], [@book.first_published_year, @book.alternate_titles, @book.cleared_fields.count]
      end

      test "alternate titles replace through the Writer with source admin" do
        Services::AlternateTitles::Writer.expects(:replace).with(record: @book, titles: ["Guerre"], source: :admin, user: @user).returns(nil)

        assert call({"alternate_titles" => ["Guerre"]}).success?
      end
    end
  end
end
