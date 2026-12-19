# frozen_string_literal: true

module Services
  module RankingConfigurations
    # Sets `year` on old global rankings named "The Best Books of YYYY". Years
    # lived only in the name on those rows, so the year_rankings scope cannot see
    # them until this runs. It runs before CreateYear in the daily job so a year
    # ranking is never seeded from the main ranking while older ones sit unseen.
    #
    # Only unarchived, global, non-primary rankings with a nil year are touched,
    # matching year_rankings and its unique index. A ranking whose parsed year
    # another year ranking already holds is skipped, not raised on.
    class BackfillYears
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(config_class:)
        new(config_class: config_class).call
      end

      def initialize(config_class:)
        @config_class = config_class
      end

      def call
        set = []
        skipped = []
        taken = @config_class.year_rankings.pluck(:year).to_set

        @config_class.where(global: true, primary: false, archived: false, year: nil).order(:id).find_each do |config|
          year = config.name[/\bof (\d{4})\b/, 1]&.to_i

          if year.nil?
            skipped << {id: config.id, name: config.name, reason: "no year in the name"}
          elsif taken.include?(year)
            skipped << {id: config.id, name: config.name, reason: "#{year} already has a year ranking"}
          else
            # save!(validate: false): this writes one integer and must not be
            # aborted by an unrelated invalid column.
            config.year = year
            config.save!(validate: false)
            taken << year
            set << {id: config.id, name: config.name, year: year}
          end
        end

        Result.new(success?: true, data: {set: set, skipped: skipped}, errors: [])
      end
    end
  end
end
