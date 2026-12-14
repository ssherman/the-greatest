# frozen_string_literal: true

require "test_helper"

class PageHeaderComponentTest < ViewComponent::TestCase
  test "renders the title as the only h1" do
    render_inline(PageHeaderComponent.new(title: "Reading Goals"))

    assert_selector "header h1", count: 1, text: "Reading Goals"
  end

  test "title wraps long words" do
    render_inline(PageHeaderComponent.new(title: "A" * 200))

    assert_selector "h1.\\[overflow-wrap\\:anywhere\\]"
  end

  test "renders the description" do
    render_inline(PageHeaderComponent.new(title: "Goals", description: "Track completed books"))

    assert_selector "header p", text: "Track completed books"
  end

  test "omits the description paragraph when there is none" do
    render_inline(PageHeaderComponent.new(title: "Goals"))

    assert_no_selector "header p"
  end

  test "renders slots with before_title ahead of the h1" do
    render_inline(PageHeaderComponent.new(title: "Goals")) do |header|
      header.with_before_title { "Back link" }
      header.with_after_title { "By Ann" }
      header.with_actions { "New goal" }
    end

    html = page.native.to_html
    assert_includes html, "By Ann"
    assert_includes html, "New goal"
    assert_operator html.index("Back link"), :<, html.index("<h1")
  end

  test "renders without a signed-in user" do
    render_inline(PageHeaderComponent.new(title: "A cached page"))

    assert_selector "h1", text: "A cached page"
  end

  test "description wraps long words" do
    render_inline(PageHeaderComponent.new(title: "Goals", description: "x" * 200))

    assert_selector "header p.\\[overflow-wrap\\:anywhere\\]"
  end
end
