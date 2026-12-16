# frozen_string_literal: true

module Services
  module Books
    module GoodreadsImports
      # Saves every book an import has settled so far to the member's library,
      # a batch at a time (save_books), until a call takes none. Each batch is
      # its own transaction (WriteLibrary), so a restart loses at most the
      # batch in hand and nothing saved before it. An error is the caller's
      # to handle: the run takes its retries, and the next save picks up
      # where this one stopped.
      #
      # The run's own saves pass heartbeat: true, which touches the import
      # after each batch that took books: the recovery sweep reads updated_at
      # as the run's sign of life (RecoverImports), and a long save is a run
      # at work. A settle job calls this too and must not pass it, or it would
      # make a dead run look alive.
      #
      # Every call takes at least one book's pending rows (they are saved or
      # skipped, never left pending), so the loop cannot need more calls than
      # the import has rows. One that does has something wrong with it (a
      # save that reports books but writes none) and is raised, rather than
      # left to spin.
      class SaveSettled
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(import:, heartbeat: false)
          new(import: import, heartbeat: heartbeat).call
        end

        def initialize(import:, heartbeat: false)
          @import = import
          @heartbeat = heartbeat
        end

        def call
          limit = Rails.application.config.x.goodreads_imports.save_books
          most_calls = @import.rows.count + 1
          total = 0
          calls = 0
          loop do
            calls += 1
            raise "the library save did not run out of books after #{most_calls} calls" if calls > most_calls

            taken = WriteLibrary.call(import: @import, limit: limit).data[:books].to_i
            break if taken.zero?

            total += taken
            @import.touch if @heartbeat
          end
          Result.new(success?: true, data: {books: total}, errors: [])
        end
      end
    end
  end
end
