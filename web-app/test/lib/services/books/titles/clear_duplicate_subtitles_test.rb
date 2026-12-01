# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Titles
      class ClearDuplicateSubtitlesTest < ActiveSupport::TestCase
        def make(title, subtitle) = ::Books::Book.create!(title: title, subtitle: subtitle)

        test "clears a subtitle the title ends with and keeps the title" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal [1, "Whatever It Takes: Geoffrey Canada's Quest"], [result.data[:changed], book.reload.title]
          assert_nil book.subtitle
          assert_empty book.cleared_fields
        end

        test "a dry run changes nothing" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")

          result = ClearDuplicateSubtitles.call(dry_run: true)

          assert_equal 1, result.data[:changed]
          assert_equal [book.id], result.data[:changes].map { |c| c[:id] }
          assert_equal "Geoffrey Canada's Quest", book.reload.subtitle
        end

        test "a protected subtitle is skipped and counted" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")
          book.human_set_fields.create!(field_name: "subtitle", set_via: :admin_ui)

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal [0, 1], [result.data[:changed], result.data[:skipped_protected]]
          assert_equal "Geoffrey Canada's Quest", book.reload.subtitle
        end

        test "a subtitle that is not at the end of the title is left alone" do
          book = make("Quest for Glory: A Tale", "Quest")

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal 0, result.data[:changed]
          assert_equal "Quest", book.reload.subtitle
        end

        test "a word fragment is not a duplicate" do
          book = make("The Conquest", "quest")

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal 0, result.data[:changed]
          assert_equal "quest", book.reload.subtitle
        end

        test "a match across other punctuation is cleared and the title kept" do
          book = make("Rom und Karthago. Der Kampf ums Mittelmeer.", "Der Kampf ums Mittelmeer")

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal 1, result.data[:changed]
          assert_nil book.reload.subtitle
          assert_equal "Rom und Karthago. Der Kampf ums Mittelmeer.", book.title
        end

        test "a subtitle edited after the batch load is not cleared from the stale decision" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")
          stale = ::Books::Book.find(book.id)
          book.update!(subtitle: "A Different Subtitle")

          relation = mock("relation")
          relation.stubs(:find_each).yields(stale)
          ::Books::Book.stubs(:where).with(ClearDuplicateSubtitles::CANDIDATES).returns(relation)
          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal 0, result.data[:changed]
          assert_equal "A Different Subtitle", book.reload.subtitle
        end

        test "a subtitle protected after the batch load is not cleared from the stale decision" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")
          stale = ::Books::Book.find(book.id)
          book.human_set_fields.create!(field_name: "subtitle", set_via: :admin_ui)
          relation = mock("relation")
          relation.stubs(:find_each).yields(stale)
          ::Books::Book.stubs(:where).with(ClearDuplicateSubtitles::CANDIDATES).returns(relation)

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal [0, 1], [result.data[:changed], result.data[:skipped_protected]]
          assert_equal "Geoffrey Canada's Quest", book.reload.subtitle
        end

        test "a book deleted after the batch load is skipped without aborting" do
          book = make("Whatever It Takes: Geoffrey Canada's Quest", "Geoffrey Canada's Quest")
          stale = ::Books::Book.find(book.id)
          book.destroy!
          relation = mock("relation")
          relation.stubs(:find_each).yields(stale)
          ::Books::Book.stubs(:where).with(ClearDuplicateSubtitles::CANDIDATES).returns(relation)

          result = ClearDuplicateSubtitles.call(dry_run: false)

          assert_equal [true, 0, 0], [result.success?, result.data[:changed], result.data[:skipped_protected]]
        end
      end
    end
  end
end
