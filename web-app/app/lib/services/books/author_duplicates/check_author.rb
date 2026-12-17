# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # The whole duplicate check for one author: ask the AI for a Latin spelling if the name needs
      # one, find the other records that may be the same person, ask whether they are, then compare
      # every book the surviving records hold, and raise what it finds as pairs. Nothing here merges or
      # edits a book or an author; the Latin spelling is only stored on the check row.
      #
      # The snapshot is taken before any list is read, so a book that arrives while the AI is
      # answering is not marked as seen and the author stays due. A failed AI answer leaves
      # `attempted_at` set and `checked_at` empty, which keeps the author due.
      class CheckAuthor
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        RAISED = %w[high medium].freeze

        def self.call(author:, latin_task: ::Services::Ai::Tasks::Books::LatinNameTask,
          authors_task: ::Services::Ai::Tasks::Books::GroupSameAuthorsTask,
          books_task: ::Services::Ai::Tasks::Books::GroupSameBooksTask)
          new(author, latin_task, authors_task, books_task).call
        end

        def initialize(author, latin_task, authors_task, books_task)
          @author = author
          @latin_task = latin_task
          @authors_task = authors_task
          @books_task = books_task
          @pairs = 0
          @chat = nil
          @low = []
          @asked = false
        end

        def call
          @members = nil
          check = row_for(@author.id)
          check.update!(attempted_at: Time.current)

          unless Services::Books::Authors::AuthorKind.kind(@author) == :person
            save_checked(check, Snapshot.call([@author.id])[@author.id])
            return success(:not_a_person)
          end

          if needs_latin?(check)
            failure = ask_latin(check)
            return failure if failure
          end

          group = Group.call(author: @author)
          seen = Snapshot.call(group.map(&:id))
          @asked_ids = group.map(&:id)

          members = group
          if group.size > 1
            failure = ask_authors(group)
            return failure if failure
            members = @members
          end
          @confirmed = members

          entries = BookList.call(members.map(&:id))
          if entries.size >= 2
            failure = compare_books(members, entries)
            return failure if failure
          end

          save_all(check, seen, entries.size) if ::Books::Author.exists?(@author.id)
          success((@asked || entries.size >= 2) ? :compared : :nothing_to_compare)
        end

        private

        def needs_latin?(check)
          check.latin_asked_at.nil? && !@author.name.match?(/[A-Za-z]/)
        end

        def ask_latin(check)
          titles = Services::Books::Authors::AuthorProfile.new(@author).titles
          result = @latin_task.new(author_name: @author.name, titles: titles, parent: @author).call
          return failed(result.error) unless result.success?

          check.update!(latin_key: Services::Text::PersonNameKey.call(result.data[:name]), latin_asked_at: Time.current)
          nil
        end

        # Sets @members: the records the AI calls the same person as this author, this author first.
        def ask_authors(group)
          @asked = true
          result = @authors_task.new(author_lines: group.map { |a| AuthorLine.call(a) }, parent: @author).call
          return failed(result.error) unless result.success?

          @chat = result.ai_chat
          answered = result.data[:groups].map { |g| {ids: g[:members].map { |n| group[n - 1].id }, confidence: g[:confidence], reason: result.data[:reasoning]} }
          raised, unsure = answered.partition { |g| RAISED.include?(g[:confidence]) }
          @low += unsure.map { |g| {item_type: "Books::Author", ids: g[:ids].sort, reason: g[:reason]} }
          @pairs += RaisePairs.call(item_type: "Books::Author", groups: raised)
          mine = raised.find { |g| g[:ids].include?(@author.id) }
          @members = mine ? group.select { |a| mine[:ids].include?(a.id) } : [@author]
          nil
        end

        def compare_books(members, entries)
          hints = Hints.for(entries)
          result = CompareBooks.call(author_names: members.map(&:name), entries: entries, hints: hints, parent: @author, task_class: @books_task)
          return failed(result.errors.first) unless result.success?

          @chat = result.data[:ai_chat]
          @low += result.data[:low].map { |g| {item_type: "Books::Book", ids: g[:ids], reason: g[:reason]} }
          @pairs += RaisePairs.call(item_type: "Books::Book", groups: result.data[:groups], hints: hints)
          nil
        end

        # This author's row, then the rows of the other records the AI confirmed as the same person
        # (their lists were compared too), each only when nothing else about it is left unasked.
        def save_all(check, seen, books_count)
          save_checked(check, seen[@author.id], books_count: books_count, pairs_raised: @pairs, low_confidence: @low, ai_chat: @chat)
          asked_ids = @asked_ids
          @confirmed.reject { |other| other.id == @author.id }.each do |other|
            snapshot = seen[other.id]
            next unless (snapshot.author_ids - asked_ids).empty?
            next unless ::Books::Author.exists?(other.id)

            asked = ::Books::AuthorDuplicateCheck.where(author_id: other.id).where.not(latin_asked_at: nil).exists?
            next unless other.name.match?(/[A-Za-z]/) || asked

            save_checked(row_for(other.id), snapshot)
          end
        end

        def save_checked(check, seen, **extra)
          check.update!(seen_book_keys: seen.book_keys, seen_author_ids: seen.author_ids,
            checked_at: Time.current, attempted_at: nil, **extra)
        end

        def row_for(author_id)
          ::Books::AuthorDuplicateCheck.create_or_find_by!(author_id: author_id)
        end

        def success(outcome)
          Result.new(success?: true, errors: [], data: {outcome: outcome, pairs_raised: @pairs})
        end

        def failed(message)
          Result.new(success?: false, data: nil, errors: [message.to_s])
        end
      end
    end
  end
end
