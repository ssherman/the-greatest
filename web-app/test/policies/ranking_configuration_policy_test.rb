# frozen_string_literal: true

require "test_helper"

class RankingConfigurationPolicyTest < ActiveSupport::TestCase
  setup do
    @owner = users(:regular_user)
    @admin = users(:admin_user)
    @editor = users(:editor_user)
    @config = ranking_configurations(:books_user)
    @shared = ranking_configurations(:books_user_shared)
  end

  test "creating needs a signed-in member" do
    assert RankingConfigurationPolicy.new(users(:regular_user), RankingConfiguration).create?
    refute RankingConfigurationPolicy.new(users(:books_viewer_user), RankingConfiguration).create?
    refute RankingConfigurationPolicy.new(users(:user_with_expired_membership), RankingConfiguration).create?
    refute RankingConfigurationPolicy.new(users(:agent_runner_service_account), RankingConfiguration).create?
    refute RankingConfigurationPolicy.new(nil, RankingConfiguration).create?
    assert RankingConfigurationPolicy.new(users(:books_viewer_user), RankingConfiguration).index?
    refute RankingConfigurationPolicy.new(nil, RankingConfiguration).index?
  end

  test "a lapsed owner keeps show, destroy, state and update_details but loses tuning" do
    @owner.memberships.update_all(status: Membership.statuses[:canceled], current_period_end: 1.day.ago)
    [:show?, :destroy?, :state?, :update_details?].each { |a| assert RankingConfigurationPolicy.new(@owner.reload, @config).public_send(a), a }
    [:edit?, :update?, :refresh?, :manage_lists?].each { |a| refute RankingConfigurationPolicy.new(@owner, @config).public_send(a), a }
  end

  test "only the owner may manage a configuration, shared or not" do
    [:show?, :edit?, :update?, :update_details?, :destroy?, :refresh?, :state?, :manage_lists?].each do |action|
      assert RankingConfigurationPolicy.new(@owner, @config).public_send(action), action
      assert RankingConfigurationPolicy.new(@owner, @shared).public_send(action), action
      refute RankingConfigurationPolicy.new(@editor, @shared).public_send(action), "#{action}: a domain editor is not the owner"
      refute RankingConfigurationPolicy.new(@admin, @config).public_send(action), "#{action}: an admin is not the owner"
      refute RankingConfigurationPolicy.new(nil, @shared).public_send(action), action
    end
  end

  test "scope returns only the user's own rows" do
    # regular_user also owns music_albums_user_shared (a different type) --
    # the scope is type-agnostic, so it belongs in the expected set too.
    other_type = ranking_configurations(:music_albums_user_shared)

    assert_equal [@config.id, @shared.id, other_type.id].sort,
      RankingConfigurationPolicy::Scope.new(@owner, RankingConfiguration).resolve.pluck(:id).sort
    assert_empty RankingConfigurationPolicy::Scope.new(@admin, RankingConfiguration).resolve
    assert_empty RankingConfigurationPolicy::Scope.new(nil, RankingConfiguration).resolve
  end
end
