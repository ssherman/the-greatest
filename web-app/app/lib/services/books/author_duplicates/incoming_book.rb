# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Before an import creates a book: finds the books we already hold by the author and asks the AI
      # whether the incoming one is among them. It only asks; nothing is merged, created or raised.
      #
      # The author records are the catalog person authors whose name keys match the incoming names (the
      # same key the importer matches on, so "J. Quill" does not find "Jane Quill"). When there is
      # nothing to compare against, the task class is never built.
      class IncomingBook
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        MAX_AUTHORS = 30
        MAX_BOOKS = 400

        def self.call(...) = new(...).call

        def initialize(title:, author_names:, subtitle: nil, year: nil, exclude_ids: [], parent: nil, task_class: ::Services::Ai::Tasks::Books::SameWorkInListTask)
          @title = title
          @subtitle = subtitle
          @author_names = Array(author_names)
          @year = year
          @exclude_ids = Array(exclude_ids)
          @parent = parent
          @task_class = task_class
        end

        def call
          return nothing_to_ask if @title.to_s.strip.empty?

          authors = matching_authors
          return nothing_to_ask if authors.empty?

          entries = BookList.call(authors.map(&:id)).reject { |entry| @exclude_ids.include?(entry.id) }.first(MAX_BOOKS)
          return nothing_to_ask if entries.empty?

          answer = @task_class.new(incoming: incoming_line, author_names: authors.map(&:name).uniq,
            book_lines: entries.map { |entry| BookLine.call(entry) }, parent: @parent).call
          return Result.new(success?: false, data: {asked: true}, errors: [answer.error]) unless answer.success?

          Result.new(success?: true, errors: [], data: {
            asked: true, book: named_book(entries, answer.data[:number]),
            confidence: answer.data[:confidence], reason: answer.data[:reason], ai_chat: answer.ai_chat
          })
        end

        private

        def nothing_to_ask = Result.new(success?: true, data: {asked: false}, errors: [])

        def incoming_line
          [::DataImporters::Books::Book::TitleForms.full(@title, @subtitle), @year].compact_blank.join(" | ")
        end

        # Person authors sharing a name key; when more than MAX_AUTHORS, the ones with the most books.
        def matching_authors
          keys = ::Services::Text::PersonNameKey.all(@author_names)
          return [] if keys.empty?

          authors = ::Books::Author.catalog.where("name_keys && ARRAY[?]::varchar[]", keys).to_a
            .select { |author| ::Services::Books::Authors::AuthorKind.kind(author) == :person }
          return authors if authors.size <= MAX_AUTHORS

          counts = ::Books::BookAuthor.where(author_id: authors.map(&:id)).group(:author_id).count
          authors.sort_by { |author| [-counts.fetch(author.id, 0), author.id] }.first(MAX_AUTHORS)
        end

        # nil when the AI named none, or the book it named has been deleted since the list was read.
        def named_book(entries, number)
          return nil if number.nil?

          id = entries[number - 1]&.id
          id && ::Books::Book.find_by(id: id)
        end
      end
    end
  end
end
