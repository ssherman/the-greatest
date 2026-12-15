# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Each list's western percentage as it stands now, for the lists the western penalty
      # applies to (location specific lists are exempt). Captured before the cleanup and again
      # after the label recalculation, the diff is the full western shift, including books that
      # moved to a western country through a merge. Read only.
      class WesternBaseline
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call = new.call

        def call
          western_ids = ::Books::Country.with_label("western").pluck(:id)
          rows = ::Books::List.where(location_specific: [false, nil]).order(:id).filter_map do |list|
            percentage = list.percentage_western(western_country_ids: western_ids)
            {list_id: list.id, name: list.name, percentage_western: percentage} unless percentage.nil?
          end
          Result.new(success?: true, data: {rows: rows}, errors: [])
        end
      end
    end
  end
end
