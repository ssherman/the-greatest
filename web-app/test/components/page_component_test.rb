# frozen_string_literal: true

require "test_helper"

class PageComponentTest < ViewComponent::TestCase
  test "wide renders full width with vertical rhythm" do
    render_inline(PageComponent.new(shape: :wide)) { "x" }

    assert_selector "div.space-y-8", text: "x"
    assert_no_selector ".max-w-3xl"
  end

  test "narrow centers a 3xl column" do
    render_inline(PageComponent.new(shape: :narrow)) { "x" }

    assert_selector "div.mx-auto.max-w-3xl.space-y-8", text: "x"
  end

  test "never adds a container" do
    %i[wide narrow].each do |shape|
      render_inline(PageComponent.new(shape: shape)) { "x" }

      assert_no_selector ".container"
    end
  end

  test "unknown shape raises" do
    assert_raises(ArgumentError) { PageComponent.new(shape: :medium) }
  end

  test "passes html options through" do
    render_inline(PageComponent.new(shape: :wide, id: "p",
      data: {controller: "user-list-completion", testid: "page"})) { "x" }

    assert_selector "div#p[data-controller='user-list-completion'][data-testid='page']"
  end

  test "appends a class option" do
    render_inline(PageComponent.new(shape: :wide, class: "extra")) { "x" }

    assert_selector "div.space-y-8.extra"
  end
end
