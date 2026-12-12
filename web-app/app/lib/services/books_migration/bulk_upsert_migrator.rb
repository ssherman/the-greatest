module Services
  module BooksMigration
    # Base for high-volume join/child tables: streams legacy rows, maps each to zero
    # or more target row hashes (build_rows), and bulk-upserts them with upsert_all in
    # batches — no per-row AR callbacks, no giant wrapping transaction (each batch is
    # its own statement, so a mid-run failure leaves prior batches committed and the
    # run resumes idempotently). Idempotent on the target's unique index. Subclasses
    # define: legacy_model, model_key, target_model, unique_by, build_rows(attrs);
    # optionally preload_context / finalize / upsert_batch.
    #
    # NOTE: finalize runs OUTSIDE without_search_indexing (after the block). Keep it
    # callback-free (raw SQL / update_all), or search-index requests will leak.
    class BulkUpsertMigrator < Migrator
      UPSERT_BATCH = 1000

      def call
        @count = 0
        buffer = []
        preload_context
        Services::BooksMigration.without_search_indexing do
          legacy_each do |attrs|
            next unless in_sync_scope?(attrs)

            build_rows(attrs).each { |row| buffer << row }
            if buffer.size >= upsert_batch
              flush(buffer)
              buffer = []
            end
          rescue => e
            raise "#{model_key} migration failed at legacy id=#{attrs["id"]} (#{@count} rows upserted): #{e.message}"
          end
          flush(buffer) if buffer.any?
        end
        finalize
        {success: true, data: {model: model_key, count: @count}.merge(extra_result_data)}
      rescue => e
        {success: false, error: e.message, data: {model: model_key, count: @count}}
      end

      private

      def upsert_batch
        UPSERT_BATCH
      end

      def preload_context
      end

      def flush(rows)
        target_model.upsert_all(rows, unique_by: unique_by, on_duplicate: on_duplicate, record_timestamps: record_timestamps?)
        @count += rows.size
      end

      # What a conflicting row's update does. :update (Rails' default) copies
      # every column; a subclass that must keep some of the existing row's
      # values returns an Arel.sql SET list instead.
      def on_duplicate
        :update
      end

      # Whether upsert_all should auto-fill created_at/updated_at. Default true;
      # a subclass that preserves legacy timestamps (and supplies them in build_rows)
      # overrides this to false.
      def record_timestamps?
        true
      end
    end
  end
end
