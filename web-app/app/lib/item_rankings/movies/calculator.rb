# frozen_string_literal: true

module ItemRankings
  module Movies
    class Calculator < ItemRankings::Calculator
      protected

      def item_type
        "Movies::Movie"
      end
    end
  end
end
