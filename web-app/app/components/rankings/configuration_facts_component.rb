# frozen_string_literal: true

# The live numbers behind the current rankings.
#
# The weight floor is derived per configuration as
# RankingConfiguration#weight_floor (max(min_list_weight, 0)) rather than
# printed straight from min_list_weight -- total penalty is capped at 100%,
# so weight can never fall below 0, and a negative stored minimum (books
# carries -50) is unreachable, but a positive one (music, games carry 1) is
# reachable and must be shown.
#
# list_length_rules and voter_count_rules are passed in from
# ExplainerData rather than computed here: both issue real queries
# (RankingConfiguration#list_length_rule and #voter_count_rule), and the
# spec requires every query to live in ExplainerData so the N+1 guard has one
# place to point at.
class Rankings::ConfigurationFactsComponent < ViewComponent::Base
  def initialize(configurations:, list_length_rules:, voter_count_rules:)
    @configurations = configurations
    @list_length_rules = list_length_rules
    @voter_count_rules = voter_count_rules
  end

  private

  attr_reader :configurations, :list_length_rules, :voter_count_rules

  def weight_floor(configuration) = configuration.weight_floor

  def typical_list_length(configuration)
    rule = list_length_rules[configuration]
    "#{number_with_delimiter(rule.length)} (#{rule.fixed? ? "set by us" : "median of all lists"})"
  end

  def voters_for_full_credit(configuration)
    rule = voter_count_rules[configuration]
    if rule.fixed?
      number_with_delimiter(rule.full_credit)
    elsif rule.full_credit
      "#{number_with_delimiter(rule.full_credit)} (median of its lists)"
    else
      "not recorded"
    end
  end
end
