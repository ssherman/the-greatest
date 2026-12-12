# frozen_string_literal: true

require "test_helper"

class Books::HomeIntroComponentTest < ViewComponent::TestCase
  setup { @config = ranking_configurations(:books_global) }

  test "banner links to the launch post with a relative path" do
    render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :banner))

    assert_text "NEW"
    assert_text "The Greatest Books has been rebuilt."
    assert_link "See what changed", href: "/news/the-new-greatest-books-is-here"
  end

  test "intro shows the since-2009 line, the live list count, and the rankings link" do
    active_list = Books::List.create!(name: "Active Intro List", status: :active)
    RankedList.create!(ranking_configuration: @config, list: active_list)
    expected = @config.ranked_lists.with_active_list.count
    assert_operator expected, :>, 0

    render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :intro))

    assert_text "Ranking books since 2009"
    assert_text "We combine #{expected} published lists from critics, authors and readers", normalize_ws: true
    assert_link "How the ranking works", href: "/rankings"
    assert_no_selector "a[href$='/my/rankings']"
  end

  test "intro renders 0 when the ranking has no active lists" do
    RankedList.where(ranking_configuration: @config).delete_all

    render_inline(Books::HomeIntroComponent.new(ranking_configuration: @config, part: :intro))

    assert_text "We combine 0 published lists"
  end

  test "rejects an unknown part" do
    assert_raises(ArgumentError) { Books::HomeIntroComponent.new(ranking_configuration: @config, part: :footer) }
  end
end
