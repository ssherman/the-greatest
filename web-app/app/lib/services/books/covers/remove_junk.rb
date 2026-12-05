# frozen_string_literal: true

module Services
  module Books
    module Covers
      # One-off clean-up of images that fail the cover rules (the 60x40 GIF
      # placeholders and 110x1 slivers the old importers kept). Only images whose
      # blob has a recorded width and height are judged; an image with no recorded
      # size is counted and left alone, because we cannot say it is junk.
      class RemoveJunk
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        PARENT_TYPES = %w[Books::Book Books::Edition].freeze
        BATCH = 500
        WIDTH_SQL = "(NULLIF(asb.metadata, '')::jsonb ->> 'width')::integer"
        HEIGHT_SQL = "(NULLIF(asb.metadata, '')::jsonb ->> 'height')::integer"

        def self.call(**)
          new(**).call
        end

        def initialize(apply: false, limit: nil)
          @apply = apply
          @limit = limit
        end

        def call
          rows = junk_rows
          by_size = Hash.new(0)
          by_month = Hash.new(0)
          rows.each do |_id, width, height, created_at|
            by_size["#{width}x#{height}"] += 1
            by_month[created_at.utc.strftime("%Y-%m")] += 1
          end

          Result.new(success?: true, errors: [], data: {
            by_size: by_size.sort_by { |_, n| -n }.to_h,
            by_month: by_month.sort.to_h,
            unknown_dimensions: unknown_dimensions,
            destroyed: @apply ? destroy(rows.map(&:first)) : 0
          })
        end

        private

        def base
          Image.where(parent_type: PARENT_TYPES).joins(<<~SQL.squish)
            INNER JOIN active_storage_attachments asa
              ON asa.record_type = 'Image' AND asa.record_id = images.id AND asa.name = 'file'
            INNER JOIN active_storage_blobs asb ON asb.id = asa.blob_id
          SQL
        end

        def junk_rows
          min = Rules::MIN_SIDE
          scope = base
            .where("#{WIDTH_SQL} IS NOT NULL AND #{HEIGHT_SQL} IS NOT NULL")
            .where("#{WIDTH_SQL} < ? OR #{HEIGHT_SQL} < ? OR #{HEIGHT_SQL}::float / #{WIDTH_SQL} < ? OR #{HEIGHT_SQL}::float / #{WIDTH_SQL} > ?",
              min, min, Rules::RATIO.begin, Rules::RATIO.end)
            .order("images.id")
          scope = scope.limit(@limit) if @limit
          scope.pluck(Arel.sql("images.id"), Arel.sql(WIDTH_SQL), Arel.sql(HEIGHT_SQL), Arel.sql("images.created_at"))
        end

        def unknown_dimensions
          base.where("#{WIDTH_SQL} IS NULL OR #{HEIGHT_SQL} IS NULL").count
        end

        def destroy(ids)
          ids.each_slice(BATCH).sum do |slice|
            Image.where(id: slice).to_a.each(&:destroy!).size
          end
        end
      end
    end
  end
end
