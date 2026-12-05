# frozen_string_literal: true

require "test_helper"

class Books::RankStatsComponentTest < ViewComponent::TestCase
  def render_stats(rank: 1, score: BigDecimal("3873.16"), ranked_count: 21249, list_count: 111)
    item = RankedItem.new(rank: rank, score: score)
    render_inline(Books::RankStatsComponent.new(ranked_item: item, ranked_count: ranked_count, list_count: list_count))
  end

  test "shows rank, ranked count, score and list count" do
    render_stats

    assert_text "#1"
    assert_text "of 21,249 books"
    assert_text "3,873.16"
    assert_text "111"
  end

  test "links to how scores work and to the lists card" do
    render_stats

    assert_selector "a[href='/rankings#how-scores-work']", text: "how scores work"
    assert_selector "a[href='#lists']", text: "see the lists"
  end

  test "renders exactly three stats, each with a description line" do
    render_stats

    assert_selector "[data-testid='rank-stats'] .stat", count: 3
    assert_selector ".stat .stat-desc", count: 3
  end

  test "formats a whole score with two decimals" do
    render_stats(score: BigDecimal(100))

    assert_text "100.00"
  end

  test "renders nothing without a ranked item" do
    render_inline(Books::RankStatsComponent.new(ranked_item: nil, ranked_count: nil, list_count: 3))

    assert_no_selector "[data-testid='rank-stats']"
    assert_equal "", page.text.strip
  end

  test "with no lists the third line is plain text, not a link" do
    render_stats(list_count: 0)

    assert_text "none"
    assert_no_selector "a[href='#lists']"
  end
end
