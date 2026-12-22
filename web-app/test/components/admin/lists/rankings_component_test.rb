# frozen_string_literal: true

require "test_helper"

class Admin::Lists::RankingsComponentTest < ViewComponent::TestCase
  setup do
    @list = lists(:books_list) # on books_global through the books_ranked_list fixture
    @main = ranking_configurations(:books_global)
    @year_2025 = ranking_configurations(:books_year_2025)
    @inherited = ranking_configurations(:books_inherited)
    @member = ranking_configurations(:books_user)

    @year_2024 = Books::RankingConfiguration.create!(
      name: "The Best Books of 2024", global: true, primary: false, archived: false, year: 2024
    )

    [@year_2025, @year_2024, @inherited, @member].each do |configuration|
      RankedList.create!(list: @list, ranking_configuration: configuration)
    end
  end

  test "global_placements puts Main first, then years newest first, then the rest by name, and leaves out member rankings" do
    ids = component.global_placements.map(&:ranking_configuration_id)

    assert_equal [@main.id, @year_2025.id, @year_2024.id, @inherited.id], ids
  end

  test "member_rankings_count counts only member-owned placements" do
    assert_equal 1, component.member_rankings_count
  end

  test "kind_label is Main, the year, Archived, or Global" do
    assert_equal "Main", component.kind_label(@main)
    assert_equal "2025", component.kind_label(@year_2025)
    assert_equal "Global", component.kind_label(@inherited)

    @inherited.update!(archived: true)
    assert_equal "Archived", component.kind_label(@inherited)
  end

  test "not_counted? is true unless the list is active" do
    @list.update_columns(status: List.statuses[:approved])
    assert component.not_counted?

    @list.update_columns(status: List.statuses[:active])
    assert_not component.not_counted?
  end

  test "ranking_path is nil for a configuration with no admin page" do
    Admin::DomainRouting.stubs(:ranking_configuration_config).returns(nil)

    assert_nil component.ranking_path(@main)
  end

  test "ranking_path points at the configuration's admin page" do
    assert_equal Admin::DomainRouting.ranking_configuration_config(@main)[:path], component.ranking_path(@main)
  end

  test "with no global placements it renders the empty state and still the member count" do
    RankedList.where(list: @list).where.not(ranking_configuration: @member).delete_all

    render_rankings(can_write: true)

    assert_text "Not on any ranking"
    assert_text "Also in 1 member ranking"
  end

  test "renders no Remove button when the user cannot write" do
    render_rankings(can_write: false)

    assert_no_button "Remove"
  end

  test "renders a Remove button per global placement when the user can write" do
    render_rankings(can_write: true)

    assert_button "Remove", count: 4
  end

  private

  def component
    Admin::Lists::RankingsComponent.new(list: @list.reload)
  end

  def render_rankings(can_write:)
    vc_test_controller.view_context_class.any_instance.stubs(:current_user_can_write?).returns(can_write)
    with_request_url("/admin/lists/#{@list.id}", host: Rails.application.config.domains[:books]) do
      render_inline(component)
    end
  end
end
