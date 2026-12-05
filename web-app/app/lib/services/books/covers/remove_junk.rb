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

        REASONS = %w[too_small bad_shape].freeze

        # only_reason: nil (both), "too_small" (a side under the floor: the
        # placeholders) or "bad_shape" (a ratio outside the range, sides fine:
        # may be real landscape covers an admin wants to look at first).
        def initialize(apply: false, limit: nil, only_reason: nil)
          raise ArgumentError, "only_reason must be one of #{REASONS.join(", ")}" if only_reason.present? && REASONS.exclude?(only_reason.to_s)

          @apply = apply
          @limit = limit
          @only_reason = only_reason.presence&.to_s
        end

        def call
          rows = junk_rows
          by_size = Hash.new(0)
          by_month = Hash.new(0)
          by_parent_type = Hash.new(0)
          by_size_by_parent_type = Hash.new { |hash, type| hash[type] = Hash.new(0) }
          rows.each do |_id, width, height, created_at, parent_type|
            by_size["#{width}x#{height}"] += 1
            by_parent_type[parent_type] += 1
            by_size_by_parent_type[parent_type]["#{width}x#{height}"] += 1
            by_month[created_at.utc.strftime("%Y-%m")] += 1
          end

          Result.new(success?: true, errors: [], data: {
            by_size: by_size.sort_by { |_, n| -n }.to_h,
            by_month: by_month.sort.to_h,
            by_parent_type: by_parent_type.sort.to_h,
            by_size_by_parent_type: by_size_by_parent_type.sort.to_h.transform_values { |sizes| sizes.sort_by { |_, n| -n }.to_h },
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
          small = "(#{WIDTH_SQL} < #{min.to_i} OR #{HEIGHT_SQL} < #{min.to_i})"
          shape = ActiveRecord::Base.sanitize_sql_array(
            ["(#{HEIGHT_SQL}::float / #{WIDTH_SQL} < ? OR #{HEIGHT_SQL}::float / #{WIDTH_SQL} > ?)", Rules::RATIO.begin, Rules::RATIO.end]
          )
          condition = case @only_reason
          when "too_small" then small
          when "bad_shape" then "(NOT #{small} AND #{shape})"
          else "(#{small} OR #{shape})"
          end
          scope = base
            .where("#{WIDTH_SQL} IS NOT NULL AND #{HEIGHT_SQL} IS NOT NULL")
            .where(condition)
            .order("images.id")
          scope = scope.limit(@limit) if @limit
          scope.pluck(Arel.sql("images.id"), Arel.sql(WIDTH_SQL), Arel.sql(HEIGHT_SQL), Arel.sql("images.created_at"), Arel.sql("images.parent_type"))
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
