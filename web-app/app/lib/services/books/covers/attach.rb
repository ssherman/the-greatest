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
          existing = primary_image
          return same_url(existing) if @url && existing&.metadata&.dig("source_url") == @url
          # Decided before any download or upload: a cover that cannot be
          # replaced makes the bytes worthless, and the sweep and every edition
          # match would otherwise pay a download and a storage round trip for it.
          return finish(:nothing_to_apply, "existing_cover_kept") if existing && !@override && !Rules.upgradeable?(existing)

          bytes = obtain
          # Magic bytes only: a declared type would let an error page through.
          type = Marcel::MimeType.for(StringIO.new(bytes))
          return finish(:refused, "bad_type") unless Image::ALLOWED_CONTENT_TYPES.include?(type)

          width, height = Dimensions.call(bytes)
          return finish(:refused, "bad_type") if width.nil?

          reason = Rules.refusal_reason(width: width, height: height)
          return finish(:refused, reason, width: width, height: height) if reason

          decide_and_attach(bytes, type, width, height)
        rescue SafeDownload::Error => e
          failed(e.reason)
        rescue ActiveRecord::ActiveRecordError, ActiveStorage::Error => e
          failed("#{e.class}: #{e.message}")
        rescue UploadError => e
          failed(e.message)
        ensure
          cleanup
        end

        private

        def same_url(existing)
          protect(existing)
          finish(:nothing_to_apply, "same_url")
        end

        # An override naming the cover already in place makes that cover the
        # caller's choice: it takes the caller's source, so an automatic source
        # cannot replace it later.
        def protect(existing)
          return unless @override
          return if Rules::PROTECTED_SOURCES.include?(existing.metadata&.dig("source"))

          existing.update!(metadata: (existing.metadata || {}).merge("source" => @source.to_s))
        end

        def obtain
          if @url
            @tempfile = SafeDownload.call(@url)
            @tempfile.read
          elsif @io
            @io.read
          else
            @from_image.file.download
          end
        end

        UploadError = Class.new(StandardError)

        # The file goes to storage before the lock and the transaction: Active
        # Storage uploads in after_commit, so an upload failure there would
        # leave a committed primary Image pointing at nothing.
        def upload_blob(bytes, type, width, height)
          io = StringIO.new(bytes)
          # Upload first, save the row after: a failed upload leaves no row.
          blob = ActiveStorage::Blob.build_after_unfurling(
            io: io,
            filename: filename_for(type),
            content_type: type,
            metadata: {"width" => width, "height" => height, "identified" => true, "analyzed" => true}
          )
          blob.upload_without_unfurling(io)
          begin
            blob.save!
          rescue
            begin
              blob.service.delete(blob.key)
            rescue
              nil
            end
            raise
          end
          blob
        rescue => e
          raise UploadError, "upload: #{e.class}: #{e.message}"
        end

        def decide_and_attach(bytes, type, width, height)
          blob = upload_blob(bytes, type, width, height)
          replaced = nil
          demoted = nil
          outcome = nil
          reason = nil
          @target.class.transaction do
            @target.class.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_NAMESPACES.fetch(@target.class.name)}, #{@target.id.to_i})")
            existing = primary_image
            if existing.nil?
              outcome = :applied
            elsif @url && existing.metadata&.dig("source_url") == @url
              protect(existing)
              outcome = :nothing_to_apply
              reason = "same_url"
            elsif @override
              demoted = existing
              outcome = :applied
            elsif Rules.upgradeable?(existing) && width > Rules.width_of(existing)
              outcome = :applied
              replaced = existing
            else
              outcome = :nothing_to_apply
              reason = "existing_cover_kept"
            end

            if outcome == :applied
              @image = create_image(blob)
              replaced&.destroy!
            end
          end
          blob.purge_later unless outcome == :applied
          finish(outcome, reason, width: width, height: height, replaced_image_id: (replaced || demoted)&.id)
        rescue
          blob&.purge_later
          raise
        end

        def create_image(blob)
          image = @target.images.build(primary: true, metadata: image_metadata)
          image.file.attach(blob)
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
