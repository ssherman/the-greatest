# frozen_string_literal: true

require "test_helper"

class PanelComponentTest < ViewComponent::TestCase
  test "renders a white bordered card" do
    render_inline(PanelComponent.new) { "x" }

    assert_selector "section.card.bg-base-100.border.border-base-300.shadow-sm .card-body", text: "x"
  end

  test "renders a titled panel with an id for aria-labelledby" do
    render_inline(PanelComponent.new(title: "Upload", title_id: "upload")) { "x" }

    assert_selector "h2#upload.card-title", text: "Upload"
  end

  test "unpadded panel wraps content for tables" do
    render_inline(PanelComponent.new(padded: false)) { "<table></table>".html_safe }

    assert_selector "section.card > div.overflow-x-auto table"
    assert_no_selector ".card-body"
  end

  test "unpadded panel refuses a title" do
    assert_raises(ArgumentError) { PanelComponent.new(title: "x", padded: false) }
  end

  test "custom tag and html options" do
    render_inline(PanelComponent.new(tag: :article, class: "mt-10", data: {testid: "member-pitch"})) { "x" }

    assert_selector "article.card.mt-10[data-testid='member-pitch']"
  end

  test "never uses base-200" do
    render_inline(PanelComponent.new(title: "t")) { "x" }

    assert_no_selector ".bg-base-200"
  end

  test "renders without a signed-in user" do
    render_inline(PanelComponent.new) { "cached" }

    assert_text "cached"
  end

  test "the bare surface matches the panel's look without the card layout" do
    surface = PanelComponent::SURFACE_CLASSES.split
    panel = PanelComponent::PANEL_CLASSES.split

    assert_equal panel - ["card"], surface - ["rounded-box"]
    assert_not_includes surface, "card"
  end

  test "title wraps long words" do
    render_inline(PanelComponent.new(title: "New token: #{"x" * 60}")) { "x" }

    assert_selector "h2.card-title.min-w-0.\\[overflow-wrap\\:anywhere\\]"
  end
end
