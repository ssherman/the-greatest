# frozen_string_literal: true

module ItemRankings
  class DatePenalty
    def self.call(list_year:, item_year:, yearly_award:, max_age:, max_penalty_percentage:)
      return nil if max_age.nil? || max_penalty_percentage.nil?

      return max_penalty_percentage / 100.0 if yearly_award || item_year.nil?

      # An undated list counts as published this year. Skipping the penalty instead
      # gave every new item on it full credit, up to five times what a dated list gives.
      year_difference = (list_year || Date.current.year) - item_year

      penalty = if year_difference <= 0
        max_penalty_percentage / 100.0
      elsif year_difference > max_age
        nil
      else
        p = ((max_age - year_difference).to_f / max_age) * max_penalty_percentage
        p / 100.0
      end

      (penalty == 0) ? nil : penalty
    end
  end
end
