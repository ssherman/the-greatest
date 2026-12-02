# frozen_string_literal: true

class Lists::WeightBreakdownComponent < ViewComponent::Base
  def initialize(ranked_list:)
    @ranked_list = ranked_list
  end

  private

  attr_reader :ranked_list

  def details
    @details ||= ranked_list&.calculated_weight_details
  end

  def penalties
    (details["penalties"] || []).sort_by { |p| -p["value"].to_f }
  end

  # Penalties the calculator skipped because so many people voted (see
  # Rankings::WeightCalculatorV1::BOOKS_CROWD_VOTER_THRESHOLD). Details
  # calculated before the waiver existed have no such key.
  def waived_penalties
    details["waived_penalties"] || []
  end

  def waived_reason
    types = waived_penalties.map { |p| p["dynamic_type"] }
    unknowns = []
    unknowns << "their names" if types.include?("voter_names_unknown")
    unknowns << "their exact number" if types.include?("voter_count_estimated")
    threshold = number_with_delimiter(waived_penalties.first["threshold"])

    "More than #{threshold} people voted, so we don't charge for not knowing #{unknowns.join(" or ")}. " \
      "Those checks are there for small panels, where a few voters either way matters."
  end

  def penalty_count_line
    case penalties.size
    when 0 then "Nothing lowers it"
    when 1 then "1 thing lowers it"
    else "#{penalties.size} things lower it"
    end
  end

  def base_weight
    pct(details.dig("base_values", "base_weight"))
  end

  def final_weight
    pct(details.dig("final_calculation", "final_weight"))
  end

  def total_penalty
    pct(details.dig("penalty_summary", "total_before_quality_bonus"))
  end

  def quality_bonus
    return nil unless details.dig("quality_bonus", "applied")

    before = details.dig("quality_bonus", "penalty_before")
    after = details.dig("quality_bonus", "penalty_after")
    return nil if before.nil? || after.nil?

    pct(before - after)
  end

  def capped_penalty
    uncapped = details.dig("final_calculation", "total_penalty_percentage")
    capped = details.dig("final_calculation", "capped_penalty_percentage")
    return nil if uncapped.nil? || capped.nil? || uncapped == capped

    pct(capped)
  end

  def floored_weight
    before_floor = details.dig("final_calculation", "weight_after_penalty")
    after_floor = details.dig("final_calculation", "weight_after_floor")
    return nil if before_floor.nil? || after_floor.nil? || before_floor == after_floor

    pct(after_floor)
  end

  def pct(value)
    return nil if value.nil?
    number_with_precision(value, precision: 1, strip_insignificant_zeros: true)
  end
end
