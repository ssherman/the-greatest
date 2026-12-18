# frozen_string_literal: true

module Services
  module Books
    module AuthorDuplicates
      # Scores the question asked before an import creates a book ("is this one of the author's books?")
      # against the saved cases. A wrong high answer puts a reader's book on the wrong record, so the
      # tool never reports better than what happened: a failed call is counted in no other bucket, and
      # every pair or book that is not asked is counted too. Makes real AI calls unless given another
      # task_class; calls run one after another. Nothing here reads the database, since the ids in a
      # case file may not exist in it.
      #
      # Two kinds of probe, from the "sample" authors only. Known: each expected pair
      # [duplicate id, the book it duplicates] whose titles differ after ExactLookup.key (an equal title
      # is matched by the finder's own rule and never reaches this question): the duplicate is taken out
      # of the author's list and sent as the incoming book, and the right answer is the other book.
      # Fresh: the three lowest-id books of each author that are in no expected pair, sent the same way;
      # the right answer is none.
      #
      # data: known {asked, right_high, right_lower, wrong_high, none, held_by_year}, fresh {asked,
      # matched_high, matched_lower, none, held_by_year} (held_by_year: a high answer the finder would
      # not act on, because the incoming year and the named book's are more than 2 apart), failed [{kind:, author:, title:, error:}] (when not empty the scores are
      # incomplete), skipped_same_title (a count), unplaced (pairs whose two ids are not both in one
      # sample case, so not asked), and details, one row for every probe except a known right_high or a
      # fresh none: {kind: (the outcome), probe:, author:, incoming:, named:, right:, confidence:, reason:}.
      # An answer is "high" for the check only when its confidence is exactly "high"; anything else
      # that names a book counts as lower. A number outside the list is a failure.
      class EvaluateIncoming
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        Probe = Data.define(:kind, :one, :incoming, :right)

        FRESH_PER_AUTHOR = 3

        def self.call(path:, expected_pairs:, task_class: ::Services::Ai::Tasks::Books::SameWorkInListTask, progress: nil)
          new(path: path, expected_pairs: expected_pairs, task_class: task_class, progress: progress).call
        end

        def initialize(path:, expected_pairs:, task_class:, progress:)
          @path = path
          @pairs = expected_pairs.map(&:to_a).uniq
          @task_class = task_class
          @progress = progress
        end

        def call
          unplaced = []
          skipped_same_title = 0
          probes = []
          @pairs.each do |duplicate_id, right_id|
            owner = cases.find { |one| [duplicate_id, right_id].all? { |id| one.entries.any? { |entry| entry.id == id } } }
            if owner.nil?
              unplaced << [duplicate_id, right_id]
              next
            end

            duplicate = owner.entries.find { |entry| entry.id == duplicate_id }
            right = owner.entries.find { |entry| entry.id == right_id }
            if key(duplicate.title) == key(right.title)
              skipped_same_title += 1
            else
              probes << Probe.new(kind: :known, one: owner, incoming: duplicate, right: right)
            end
          end

          paired_ids = @pairs.flatten.to_set
          cases.each do |one|
            one.entries.reject { |entry| paired_ids.include?(entry.id) }.sort_by(&:id).first(FRESH_PER_AUTHOR).each do |entry|
              probes << Probe.new(kind: :fresh, one: one, incoming: entry, right: nil)
            end
          end

          known = {asked: 0, right_high: 0, right_lower: 0, wrong_high: 0, none: 0, held_by_year: 0}
          fresh = {asked: 0, matched_high: 0, matched_lower: 0, none: 0, held_by_year: 0}
          failed = []
          details = []

          probes.each do |probe|
            answer = ask(probe)
            if answer.is_a?(String)
              failed << {kind: probe.kind, author: probe.one.author, title: probe.incoming.title, error: answer}
              say "#{label(probe)}: FAILED #{answer}"
              next
            end

            named = answer[:named]
            outcome = if held_by_year?(probe, named, answer[:confidence])
              :held_by_year
            elsif probe.kind == :known
              known_outcome(named, answer[:confidence], probe.right)
            else
              fresh_outcome(named, answer[:confidence])
            end
            bucket = (probe.kind == :known) ? known : fresh
            bucket[:asked] += 1
            bucket[outcome] += 1
            say "#{label(probe)}: #{outcome}#{" (#{answer[:confidence]}: #{named.title})" if named}"
            next if (probe.kind == :known && outcome == :right_high) || (probe.kind == :fresh && outcome == :none)

            details << {kind: outcome, probe: probe.kind, author: probe.one.author, incoming: probe.incoming.title, named: named&.title,
                        right: probe.right&.title, confidence: answer[:confidence], reason: answer[:reason]}
          end

          Result.new(success?: true, errors: [], data: {
            known: known, fresh: fresh, failed: failed, skipped_same_title: skipped_same_title, unplaced: unplaced, details: details
          })
        end

        private

        def say(line) = @progress&.call(line)

        def label(probe) = "#{probe.one.author} / #{probe.kind} / #{probe.incoming.title}"

        def key(title) = ::DataImporters::Books::Book::ExactLookup.key(title)

        def cases
          @cases ||= Evaluate.read_cases(@path).select { |one| one.set == "sample" }
        end

        # {named: entry or nil, confidence:, reason:}, or an error String.
        def ask(probe)
          entries = probe.one.entries.reject { |entry| entry.id == probe.incoming.id }
          incoming = [::DataImporters::Books::Book::TitleForms.full(probe.incoming.title, probe.incoming.subtitle), probe.incoming.year].compact_blank.join(" | ")
          answer = @task_class.new(incoming: incoming, author_names: [probe.one.author], book_lines: entries.map { |entry| BookLine.call(entry) }, parent: nil).call
          return answer.error.to_s unless answer.success?

          number = answer.data[:number]
          return {named: nil, confidence: answer.data[:confidence], reason: answer.data[:reason]} if number.nil?
          return "the AI named book number #{number.inspect}, which is not in the list of #{entries.size}" unless number.is_a?(Integer) && number.between?(1, entries.size)

          {named: entries[number - 1], confidence: answer.data[:confidence], reason: answer.data[:reason]}
        rescue => e
          "#{e.class}: #{e.message}"
        end

        # What the finder would do: a high answer for a book years from the incoming one never matches
        # (the finder's own year rule, shared, not copied).
        # Production also drops answers `incompatible?` refuses (adaptations, guides); this evaluation does not.
        def held_by_year?(probe, named, confidence)
          confidence == "high" && !named.nil? && ::DataImporters::FinderBase.year_conflict?(probe.incoming.year, named.year)
        end

        def known_outcome(named, confidence, right)
          return :none if named.nil?

          if named.id == right.id
            (confidence == "high") ? :right_high : :right_lower
          else
            (confidence == "high") ? :wrong_high : :none
          end
        end

        def fresh_outcome(named, confidence)
          return :none if named.nil?

          (confidence == "high") ? :matched_high : :matched_lower
        end
      end
    end
  end
end
