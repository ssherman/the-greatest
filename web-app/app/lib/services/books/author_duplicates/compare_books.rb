# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Asks the AI which of an author's books are the same work. Every call holds the whole list and all
      # the hints; a list longer than PART is asked about in parts, each call focused on one slice, and
      # groups that overlap across calls are merged. One failed call fails the comparison.
      class CompareBooks
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        PART = 100
        MAX_ALTERNATES = 10
        HINT_LABELS = {"title" => "Same title", "isbn" => "Same ISBN or ASIN", "goodreads_work" => "Same Goodreads work"}.freeze
        CONFIDENCE_ORDER = %w[low medium high].freeze

        def self.call(author_names:, entries:, hints:, parent: nil, task_class: ::Services::Ai::Tasks::Books::GroupSameBooksTask)
          new(author_names: author_names, entries: entries, hints: hints, parent: parent, task_class: task_class).call
        end

        def initialize(author_names:, entries:, hints:, parent:, task_class:)
          @author_names = author_names
          @entries = entries
          @hints = hints
          @parent = parent
          @task_class = task_class
        end

        def call
          answers = []
          chat = nil
          focuses.each do |focus|
            result = @task_class.new(author_names: @author_names, book_lines: book_lines, hint_lines: hint_lines, focus: focus, parent: @parent).call
            return Result.new(success?: false, data: nil, errors: [result.error]) unless result.success?

            chat ||= result.ai_chat
            answers.concat(result.data[:groups])
          end

          sure, unsure = answers.partition { |group| group[:confidence] != "low" }
          Result.new(success?: true, errors: [], data: {
            groups: merge(sure.map { |g| {ids: ids_of(g), confidence: g[:confidence], reason: g[:reason]} }),
            low: unsure.map { |g| {ids: ids_of(g).sort, reason: g[:reason]} }.uniq { |g| g[:ids] },
            ai_chat: chat
          })
        end

        private

        def focuses
          return [nil] if @entries.size <= PART

          (1..@entries.size).each_slice(PART).map { |slice| slice.first..slice.last }
        end

        def ids_of(group) = group[:members].map { |number| @entries[number - 1].id }

        def book_lines
          @book_lines ||= @entries.map { |entry| book_line(entry) }
        end

        def book_line(entry)
          title = ::DataImporters::Books::Book::TitleForms.full(entry.title, entry.subtitle)
          [
            title,
            (entry.alternate_titles.any? ? "also: #{entry.alternate_titles.first(MAX_ALTERNATES).join("; ")}" : nil),
            entry.year,
            (entry.collection ? "collection" : nil),
            (entry.ranked ? "ranked" : nil)
          ].compact.join(" | ")
        end

        def hint_lines
          @hint_lines ||= begin
            positions = @entries.each_with_index.to_h { |entry, index| [entry.id, index + 1] }
            @hints.members.flat_map do |kind|
              @hints.public_send(kind).filter_map do |ids|
                numbers = ids.filter_map { |id| positions[id] }.sort
                "#{HINT_LABELS.fetch(kind.to_s)}: #{numbers.join(", ")}" if numbers.size > 1
              end
            end
          end
        end

        # Groups sharing a book become one, at the lowest confidence of them, with the reason of the
        # one reported first. Output keeps the order of first appearance.
        def merge(groups)
          merged = []
          groups.each do |group|
            overlapping = merged.select { |m| (m[:ids] & group[:ids]).any? }
            combined = overlapping.reduce(group) do |a, b|
              {ids: a[:ids] | b[:ids], confidence: lower(a[:confidence], b[:confidence]), reason: a[:reason]}
            end
            first = overlapping.first
            if first
              merged[merged.index(first)] = combined.merge(reason: first[:reason])
              merged -= overlapping.drop(1)
            else
              merged << combined
            end
          end
          merged.map { |m| m.merge(ids: m[:ids].sort) }
        end

        def lower(a, b) = CONFIDENCE_ORDER[[CONFIDENCE_ORDER.index(a), CONFIDENCE_ORDER.index(b)].min]
      end
    end
  end
end
