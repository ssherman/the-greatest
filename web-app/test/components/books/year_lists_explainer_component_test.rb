# frozen_string_literal: true

require "test_helper"

class Books::YearListsExplainerComponentTest < ViewComponent::TestCase
  test "short variant links to the year-end lists section of the rankings page" do
    render_inline(Books::YearListsExplainerComponent.new(variant: :short))

    assert_selector "a[href='/rankings#year-end-lists']"
  end

  test "with a year ranking it links to that year's page" do
    render_inline(Books::YearListsExplainerComponent.new(variant: :short, year_ranking: ranking_configurations(:books_year_2025)))

    assert_selector "a[href='/rankings/years/2025']"
  end

  test "full variant links to the index of year pages" do
    render_inline(Books::YearListsExplainerComponent.new(variant: :full))

    assert_selector "a[href='/rankings/years']"
  end

  test "rejects an unknown variant" do
    assert_raises(ArgumentError) { Books::YearListsExplainerComponent.new(variant: :other) }
  end
end
