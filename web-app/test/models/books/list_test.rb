require "test_helper"

# == Schema Information
#
# Table name: lists
#
#  id                    :bigint           not null, primary key
#  activate_after_audit  :boolean          default(FALSE), not null
#  activated_at          :datetime
#  auto_generated_kind   :integer
#  auto_generated_year   :integer
#  category_specific     :boolean
#  claims                :integer          default(0), not null
#  covered_year          :integer
#  creator_specific      :boolean
#  description           :text
#  estimated_quality     :integer          default(0), not null
#  high_quality_source   :boolean
#  items_json            :jsonb
#  items_need_revision   :boolean          default(FALSE), not null
#  lease_expires_at      :datetime
#  lease_token           :string
#  location_specific     :boolean
#  name                  :string           not null
#  needs_human_at        :datetime
#  num_years_covered     :integer
#  number_of_voters      :integer
#  raw_content           :text
#  simplified_content    :text
#  source                :string
#  source_country_origin :string
#  status                :integer          default("unapproved"), not null
#  submitted_at          :datetime
#  submitter_email       :string
#  submitter_ip          :string
#  type                  :string           not null
#  url                   :string
#  voter_count_estimated :boolean
#  voter_count_unknown   :boolean
#  voter_details         :text
#  voter_names_unknown   :boolean
#  wizard_state          :jsonb
#  year_published        :integer
#  yearly_award          :boolean
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  claimed_by_id         :bigint
#  musicbrainz_series_id :string
#  submitted_by_id       :bigint
#
# Indexes
#
#  index_lists_on_activated_at                           (activated_at)
#  index_lists_on_claimed_by_id                          (claimed_by_id)
#  index_lists_on_covered_year                           (covered_year)
#  index_lists_on_submitted_at                           (submitted_at)
#  index_lists_on_submitted_by_id                        (submitted_by_id)
#  index_lists_on_type_and_auto_generated_kind_and_year  (type,auto_generated_kind,auto_generated_year) UNIQUE NULLS NOT DISTINCT WHERE (auto_generated_kind IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (claimed_by_id => users.id)
#  fk_rails_...  (submitted_by_id => users.id)
#
module Books
  class ListTest < ActiveSupport::TestCase
    # books_countries(:french) carries labels: [western]
    # books_countries(:japanese) carries labels: [asian]
    # books_books(:crime_and_punishment) has no books_book_countries row at all
    def setup
      @list = ::Books::List.create!(name: "Western Percentage Test List", status: :approved)
    end

    def add_book(book, position)
      ListItem.create!(list: @list, listable: book, position: position)
    end

    test "items_need_revision defaults to false" do
      assert_equal false, ::Books::List.create!(name: "Fresh").items_need_revision
    end

    test "returns 100.0 when every book is western" do
      add_book(books_books(:war_and_peace), 1)
      add_book(books_books(:got), 2)

      assert_in_delta 100.0, @list.percentage_western, 0.001
    end

    test "returns the western share rounded to two places" do
      add_book(books_books(:war_and_peace), 1)   # french -> western
      add_book(books_books(:got), 2)             # french -> western
      add_book(books_books(:of_mice_and_men), 3) # japanese -> not western

      # 2 of 3 = 66.666... -> 66.67
      assert_in_delta 66.67, @list.percentage_western, 0.001
    end

    test "counts a book with no country as not western" do
      add_book(books_books(:war_and_peace), 1)         # western
      add_book(books_books(:crime_and_punishment), 2)  # no country row

      assert_in_delta 50.0, @list.percentage_western, 0.001
    end

    test "returns 0.0 when no book is western" do
      add_book(books_books(:of_mice_and_men), 1)

      assert_in_delta 0.0, @list.percentage_western, 0.001
    end

    test "counts against the given western country ids" do
      add_book(books_books(:war_and_peace), 1)   # french
      add_book(books_books(:of_mice_and_men), 2) # japanese

      assert_in_delta 50.0, @list.percentage_western, 0.001
      assert_in_delta 100.0, @list.percentage_western(western_country_ids: [books_countries(:french).id, books_countries(:japanese).id]), 0.001
      assert_in_delta 0.0, @list.percentage_western(western_country_ids: []), 0.001
    end

    test "returns nil when the list has no items" do
      assert_nil @list.percentage_western
    end

    test "ignores items with no resolved book" do
      add_book(books_books(:war_and_peace), 1)
      ListItem.create!(list: @list, listable_type: "Books::Book", listable_id: nil, position: 2)

      # The unresolved item is excluded from both numerator and denominator.
      assert_in_delta 100.0, @list.percentage_western, 0.001
    end

    test "covered_year needs a year ranking for that year" do
      list = Books::List.new(name: "Best of 1971", covered_year: 1971)

      assert_not list.valid?
      assert_match(/1971/, list.errors[:covered_year].join)
      assert Books::List.new(name: "Best of 2025", covered_year: 2025).valid?
    end

    test "the year-ranking check only runs when covered_year changes" do
      list = Books::List.create!(name: "Best of 2025", covered_year: 2025)
      ranking_configurations(:books_year_2025).update_column(:archived, true)

      list.name = "Best of 2025, renamed"
      assert list.save
    end
  end
end
