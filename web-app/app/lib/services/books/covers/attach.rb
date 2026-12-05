# frozen_string_literal: true

module Services
  module Books
    module Covers
      # The one way a cover reaches a book or edition. Gets the bytes, checks
      # them by what they are (not by what the server said), applies the size
      # floor, then decides under a per-target lock whether they become the
      # primary image. Network and storage errors come back as :failed.
      class Attach
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        LOCK_NAMESPACES = {
          "Books::Book" => ::Books::MigrateCoverImageJob::ADVISORY_LOCK_NAMESPACE,
          "Books::Edition" => 0x6265696d # "beim"
        }.freeze

        def self.call(**)
          new(**).call
        end

        def initialize(target:, source:, url: nil, io: nil, content_type: nil, filename: nil, from_image: nil, metadata: {}, override: false)
          @target = target
          @source = source
          @url = url
          @io = io
          @content_type = content_type
          @filename = filename
          @from_image = from_image
          @metadata = metadata
          @override = override
        end

        def call
          return finish(:nothing_to_apply, "same_url") if @url && primary_image&.metadata&.dig("source_url") == @url

          bytes, declared_type = obtain
          type = Marcel::MimeType.for(StringIO.new(bytes), declared_type: declared_type)
          return finish(:refused, "bad_type") unless Image::ALLOWED_CONTENT_TYPES.include?(type)

          width, height = Dimensions.call(bytes)
          return finish(:refused, "bad_type") if width.nil?

          reason = Rules.refusal_reason(width: width, height: height)
          return finish(:refused, reason, width: width, height: height) if reason

          decide_and_attach(bytes, type, width, height)
        rescue Down::Error => e
          failed("download: #{e.message}")
        rescue ActiveRecord::ActiveRecordError, ActiveStorage::Error => e
          failed("#{e.class}: #{e.message}")
        ensure
          cleanup
        end

        private

        def obtain
          if @url
            @tempfile = Down.download(@url, max_size: Rules::MAX_BYTES)
            [@tempfile.read, @tempfile.content_type]
          elsif @io
            [@io.read, @content_type]
          else
            [@from_image.file.download, @from_image.file.blob.content_type]
          end
        end

        def decide_and_attach(bytes, type, width, height)
          replaced = nil
          outcome = nil
          reason = nil
          @target.class.transaction do
            @target.class.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_NAMESPACES.fetch(@target.class.name)}, #{@target.id.to_i})")
            existing = primary_image
            if existing.nil?
              outcome = :applied
            elsif @url && existing.metadata&.dig("source_url") == @url
              outcome = :nothing_to_apply
              reason = "same_url"
            elsif @override
              outcome = :applied
            elsif Rules.upgradeable?(existing) && width > Rules.width_of(existing)
              outcome = :applied
              replaced = existing
            else
              outcome = :nothing_to_apply
              reason = "existing_cover_kept"
            end

            if outcome == :applied
              @image = create_image(bytes, type, width, height)
              replaced&.destroy!
            end
          end
          finish(outcome, reason, width: width, height: height, replaced_image_id: replaced&.id)
        end

        def create_image(bytes, type, width, height)
          image = @target.images.build(primary: true, metadata: image_metadata)
          image.file.attach(
            io: StringIO.new(bytes),
            filename: filename_for(type),
            content_type: type,
            metadata: {"width" => width, "height" => height, "identified" => true, "analyzed" => true}
          )
          image.save!
          image
        end

        def image_metadata
          base = {"source" => @source.to_s}
          base["source_url"] = @url if @url
          base.merge(@metadata.to_h.stringify_keys)
        end

        def filename_for(type)
          name = @filename.presence || @tempfile.try(:original_filename).presence || @from_image&.file&.filename&.to_s || "cover"
          return name if File.extname(name).present?

          "#{name}.#{type.split("/").last.sub("jpeg", "jpg")}"
        end

        def primary_image
          @target.images.primary.order(:id).last
        end

        def finish(outcome, reason = nil, width: nil, height: nil, replaced_image_id: nil)
          Result.new(success?: true, errors: [], data: {outcome: outcome, reason: reason, image: (@image if outcome == :applied), width: width, height: height, url: @url, replaced_image_id: replaced_image_id})
        end

        def failed(message)
          Result.new(success?: false, errors: [message], data: {outcome: :failed, reason: message, image: nil, width: nil, height: nil, url: @url, replaced_image_id: nil})
        end

        def cleanup
          return unless @tempfile.respond_to?(:close)

          @tempfile.close
          @tempfile.unlink if @tempfile.respond_to?(:unlink)
        rescue
          nil
        end
      end
    end
  end
end
