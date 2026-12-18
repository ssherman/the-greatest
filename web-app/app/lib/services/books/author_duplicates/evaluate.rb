# frozen_string_literal: true

require "zlib"

module Services
  module Books
    module AuthorDuplicates
      # Scores the duplicate check against saved cases: one JSON object per author with the books the
      # AI is shown and the pairs an agent dismissed. Each author's whole list goes to the AI, the way
      # the check runs. Titles only feed the hints, since the ids in a case file may not exist in this
      # database, so nothing here reads it. Calls run one after another. Makes real AI calls unless
      # given another task_class.
      #
      # data: expected and dismissed are counts; found counts expected pairs sharing a high or medium
      # group; missed, extra and dismissed_grouped are [low_id, high_id] lists. extra is every pair in
      # such a group, in "sample" authors, that is neither expected nor dismissed (a group of three
      # counts each two members). expected holds only pairs whose two ids sit in one loaded case, so a
      # half run is not scored against the other half. dismissed counts only authors that answered,
      # and failed lists {author:, error:} for the rest: when it is not empty the scores are incomplete.
      # details has one row per listed pair for a person to read.
      class Evaluate
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        Case = Data.define(:set, :author, :entries, :not_duplicates)

        # The 35 duplicates found by hand in the 2026-12-16 sample: [duplicate id, the book it
        # duplicates], in that order. Read by both evaluate rake tasks.
        EXPECTED_PAIRS = [
          [96832, 50465], [127510, 16685], [97640, 28702], [128133, 2643], [115012, 2561], [75370, 12929],
          [113194, 77186], [169308, 10216], [127347, 36295], [121995, 25908], [141547, 2001], [113624, 40995],
          [177849, 2649], [27158, 25242], [25243, 61804], [177838, 61804], [127447, 97793], [127270, 25930],
          [127429, 1571], [127577, 44025], [73901, 4446], [96843, 5797], [127268, 78948], [127608, 78822],
          [122117, 99], [127568, 1930], [127614, 3342], [169177, 46425], [169338, 51257], [169130, 71249],
          [177351, 46855], [177475, 133320], [125935, 9441], [115555, 9441], [169586, 25990]
        ].freeze

        # Every case in a saved file, books in the order the check shows them.
        def self.read_cases(path)
          Zlib::GzipReader.open(path) { |gz| gz.each_line.map { |line| build(JSON.parse(line)) } }
        end

        def self.build(json)
          entries = json["books"].map do |book|
            BookList::Entry.new(id: book["id"], title: book["title"], subtitle: book["subtitle"], alternate_titles: book["alternate_titles"] || [],
              year: book["year"], collection: book["kind"] == "collection", ranked: book["ranked"] == true)
          end
          Case.new(set: json["set"], author: json["author"], entries: order(entries), not_duplicates: json["not_duplicates"] || [])
        end

        # Like BookList: ranked first, then by title. The file keeps ranked books in ascending id order,
        # not rank order, so the ranked ones are shown in that order.
        def self.order(entries)
          ranked, rest = entries.partition(&:ranked)
          ranked + rest.sort_by { |entry| [entry.title.downcase, entry.id] }
        end
        private_class_method :build, :order

        def self.call(path:, expected_pairs:, task_class: ::Services::Ai::Tasks::Books::GroupSameBooksTask, set: nil, progress: nil)
          new(path: path, expected_pairs: expected_pairs, task_class: task_class, set: set, progress: progress).call
        end

        def initialize(path:, expected_pairs:, task_class:, set:, progress:)
          @path = path
          @expected = expected_pairs.map { |pair| pair.sort }.uniq
          @task_class = task_class
          @set = set
          @progress = progress
        end

        def call
          expected = @expected.select { |pair| cases.any? { |one| pair.all? { |id| one.entries.any? { |entry| entry.id == id } } } }
          found = []
          extra = []
          dismissed = []
          dismissed_grouped = []
          failed = []
          details = []
          expected_set = expected.to_set

          cases.each do |one|
            comparison = compare(one)
            unless comparison.success?
              failed << {author: one.author, error: comparison.errors.first}
              say "#{one.author}: FAILED #{comparison.errors.first}"
              next
            end

            titles = one.entries.to_h { |entry| [entry.id, entry.title] }
            grouped = grouped_pairs(comparison.data[:groups])
            dismissed_here = one.not_duplicates.map(&:sort).uniq
            dismissed.concat(dismissed_here)

            hit = grouped.keys.select { |pair| expected_set.include?(pair) }
            found |= hit
            bad = grouped.keys.select { |pair| dismissed_here.include?(pair) }
            dismissed_grouped.concat(bad)
            stray = (one.set == "sample") ? grouped.keys - hit - bad : []
            extra.concat(stray)

            (stray.map { |pair| [:extra, pair] } + bad.map { |pair| [:dismissed_grouped, pair] }).each do |kind, pair|
              details << row(kind, one, pair, titles, grouped[pair])
            end
            say "#{one.author}: #{one.entries.size} books, #{grouped.size} grouped pairs, #{hit.size} expected found, #{bad.size} dismissed grouped, #{stray.size} extra"
          end

          missed = expected - found
          missed.each do |pair|
            owner = cases.find { |one| one.entries.any? { |entry| entry.id == pair.first } && one.entries.any? { |entry| entry.id == pair.last } }
            titles = owner ? owner.entries.to_h { |entry| [entry.id, entry.title] } : {}
            details << row(:missed, owner, pair, titles, nil)
          end

          Result.new(success?: true, errors: [], data: {
            expected: expected.size, found: found.size, missed: missed.sort, extra: extra.sort,
            dismissed: dismissed.size, dismissed_grouped: dismissed_grouped.sort, failed: failed, details: details
          })
        end

        private

        def say(line) = @progress&.call(line)

        def cases
          @cases ||= self.class.read_cases(@path).select { |one| @set.nil? || one.set == @set }
        end

        def compare(one)
          hints = Hints.new(title: Hints.titles(one.entries), isbn: [], goodreads_work: [])
          CompareBooks.call(author_names: [one.author], entries: one.entries, hints: hints, task_class: @task_class)
        rescue => e
          Result.new(success?: false, errors: ["#{e.class}: #{e.message}"])
        end

        # {[low, high] => group} for every pair inside a high or medium group.
        def grouped_pairs(groups)
          groups.each_with_object({}) do |group, pairs|
            group[:ids].sort.combination(2) { |pair| pairs[pair] ||= group }
          end
        end

        def row(kind, one, pair, titles, group)
          {kind: kind, author: one&.author, pair: pair, titles: pair.map { |id| titles[id] },
           reason: group&.dig(:reason), confidence: group&.dig(:confidence)}
        end
      end
    end
  end
end
