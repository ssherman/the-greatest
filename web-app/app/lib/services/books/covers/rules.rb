# frozen_string_literal: true

module Services
  module Books
    module Covers
      # The one statement of what a usable book cover is. Every cover path
      # (Amazon, legacy, Goodreads, the agent queue, the admin tool) refuses
      # and upgrades by these numbers, so they live in one place.
      module Rules
        MIN_SIDE = 80
        UPGRADE_BELOW = 200
        RATIO = (0.5..3.0)
        MAX_BYTES = 10 * 1024 * 1024
        PROTECTED_SOURCES = %w[admin admin_mcp].freeze
        BINDING_ORDER = %w[hardcover paperback mass_market ebook other leather_bound library_binding audiobook].freeze

        module_function

        def acceptable?(width:, height:)
          refusal_reason(width: width, height: height).nil?
        end

        def refusal_reason(width:, height:)
          return "too_small" if width < MIN_SIDE || height < MIN_SIDE
          return "bad_shape" unless RATIO.cover?(height.to_f / width)

          nil
        end

        # A small cover from a source nobody chose by hand. An image with no
        # recorded width is never upgradeable: we cannot say it is small.
        def upgradeable?(image)
          return false if image.nil?
          return false if PROTECTED_SOURCES.include?((image.metadata || {})["source"])

          width = width_of(image)
          !width.nil? && width < UPGRADE_BELOW
        end

        def width_of(image)
          return nil unless image&.file&.attached?

          width = image.file.blob.metadata["width"]
          width.is_a?(Numeric) ? width.to_i : nil
        end

        # SQL condition on books_books: true when the book has no usable cover.
        # Unknown width counts as usable, matching upgradeable?. Image#metadata is a
        # json column the store coder writes as a JSON string, so unwrap that first.
        def needs_cover_sql
          protected_list = PROTECTED_SOURCES.map { |s| "'#{s}'" }.join(", ")
          <<~SQL.squish
            NOT EXISTS (
              SELECT 1 FROM images
              INNER JOIN active_storage_attachments asa
                ON asa.record_type = 'Image' AND asa.record_id = images.id AND asa.name = 'file'
              INNER JOIN active_storage_blobs asb ON asb.id = asa.blob_id
              WHERE images.parent_type = 'Books::Book'
                AND images.parent_id = books_books.id
                AND images."primary" = TRUE
                AND (
                  COALESCE((CASE WHEN json_typeof(images.metadata) = 'string' THEN (images.metadata #>> '{}')::json ELSE images.metadata END) ->> 'source', '') IN (#{protected_list})
                  OR NULLIF(asb.metadata, '')::jsonb ->> 'width' IS NULL
                  OR (NULLIF(asb.metadata, '')::jsonb ->> 'width')::integer >= #{UPGRADE_BELOW}
                )
            )
          SQL
        end
      end
    end
  end
end
