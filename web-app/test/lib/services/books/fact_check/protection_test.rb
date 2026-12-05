require "test_helper"

module Services
  module Books
    module FactCheck
      class ProtectionTest < ActiveSupport::TestCase
        setup { @book = books_books(:war_and_peace) }

        def correct!(field_name, value, status)
          correction = ::Correction.create!(correctable: @book, status: :resolved, notes: "x")
          correction.correction_fields.create!(field_name: field_name, status: status, new_value: value, applied_at: Time.current)
        end

        test "a cleared, a set and a corrected field are protected; others are not" do
          @book.cleared_fields.create!(field_name: "subtitle", cleared_via: :admin_ui)
          @book.human_set_fields.create!(field_name: "original_language_id", set_via: :api)
          correct!("first_published_year", 1924, :applied)

          assert_equal Set["subtitle", "original_language_id", "first_published_year"], Protection.for(@book)
        end

        test "a pending or rejected correction protects nothing" do
          correct!("first_published_year", 1924, :pending)
          correct!("title", "X", :rejected)

          assert_empty Protection.for(@book)
        end

        test "fields outside the fact-check columns and other books are ignored" do
          @book.cleared_fields.create!(field_name: "page_range", cleared_via: :admin_ui)
          books_books(:crime_and_punishment).human_set_fields.create!(field_name: "title", set_via: :api)

          assert_equal Set.new, Protection.for(@book)
        end
      end
    end
  end
end
