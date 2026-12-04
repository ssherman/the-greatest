# frozen_string_literal: true

module Api
  # A book's place on one ranking: its rank and the raw score behind it, always
  # taken from the same RankedItem. score is a Float (never a BigDecimal, which
  # would serialize as a string) and nil exactly when rank is nil.
  RankAndScore = Data.define(:rank, :score) do
    def initialize(rank:, score:)
      super(rank: rank, score: (rank.nil? || score.nil?) ? nil : score.to_f)
    end

    def self.of(ranked_item)
      ranked_item.nil? ? none : new(rank: ranked_item.rank, score: ranked_item.score)
    end

    def self.none = new(rank: nil, score: nil)
  end
end
