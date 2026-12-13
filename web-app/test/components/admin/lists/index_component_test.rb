# frozen_string_literal: true

require "test_helper"

class Admin::Lists::IndexComponentTest < ViewComponent::TestCase
  def render_index(**prompts)
    config = {
      item_label: "Book", item_label_plural: "Books", lists_path: "/lists",
      list_path_proc: ->(l) { "/lists/#{l.id}" }, new_list_path: "/lists/new",
      edit_list_path_proc: ->(l) { "/lists/#{l.id}/edit" }, wizard_path_proc: ->(l) {},
      items_count_method: "books_count", extra_fields: [], extra_show_fields: [], list_audits: true
    }
    pagy = Pagy::Offset.new(count: 0, page: 1, limit: 25)
    with_request_url("/admin/lists", host: Rails.application.config.domains[:books]) do
      render_inline(Admin::Lists::IndexComponent.new(lists: [], pagy: pagy, domain_config: config,
        selected_status: "all", search_query: nil, **prompts))
    end
  end

  test "renders both copy buttons when given the prompts" do
    render_index(unapproved_lists_prompt: "queue prompt", new_lists_prompt: "new prompt")
    assert_selector "[data-testid='copy-unapproved-lists-prompt']"
    assert_selector "[data-testid='copy-new-lists-prompt']"
  end

  test "renders neither copy button without prompts" do
    render_index
    assert_no_selector "[data-testid='copy-unapproved-lists-prompt']"
    assert_no_selector "[data-testid='copy-new-lists-prompt']"
  end

  test "sort links keep the Needs a person and items-need-revision filters" do
    config = {
      item_label: "Book", item_label_plural: "Books", lists_path: "/lists",
      list_path_proc: ->(l) { "/lists/#{l.id}" }, new_list_path: "/lists/new",
      edit_list_path_proc: ->(l) { "/lists/#{l.id}/edit" }, wizard_path_proc: ->(l) {},
      items_count_method: "to_param", extra_fields: [], extra_show_fields: [], list_audits: true
    }
    pagy = Pagy::Offset.new(count: 0, page: 1, limit: 25)
    with_request_url("/admin/lists?needs_human=1&items_need_revision=1", host: Rails.application.config.domains[:books]) do
      render_inline(Admin::Lists::TableComponent.new(lists: [lists(:books_list)], pagy: pagy, domain_config: config, search_query: nil))
    end
    href = page.find_all("a[href*='sort=']").first[:href]
    assert_includes href, "needs_human=1"
    assert_includes href, "items_need_revision=1"
  end

  test "renders the Needs a person filter on a domain with audits" do
    render_index
    assert_selector "[data-testid='needs-human-filter']"
  end
end
