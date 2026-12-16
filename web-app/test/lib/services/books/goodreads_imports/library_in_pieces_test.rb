require "test_helper"

module Services
  module Books
    module GoodreadsImports
      # The judge for saving a library in batches. SinglePassLibrary is a frozen
      # copy of what one save wrote before batching; WriteLibrary must leave the
      # same library behind. The golden test pins today's answer to literal
      # values; the seeded tests compare the two on random libraries (100 seeds,
      # because each takes about a third of a second; LIBRARY_SEEDS=2000 raises it).
      class LibraryInPiecesTest < ActiveSupport::TestCase
        include GoodreadsLibraryHelper

        SEED_COUNT = Integer(ENV.fetch("LIBRARY_SEEDS", 100))
        SEED_GROUPS = 6

        # One row per spec entry, numbered from 1.
        MIXED = [
          {book: "War and Peace", exclusive_shelf: "read", shelves: ["classics"], shelf_positions: {"classics" => 3},
           date_read: Date.new(2021, 5, 1), date_added: Date.new(2021, 1, 1), review_body: "Long, slow, worth it."},
          {book: "War and Peace", exclusive_shelf: "read", date_read: Date.new(2021, 6, 2), rating: 4},
          {book: "Crime and Punishment", exclusive_shelf: "currently-reading", date_added: Date.new(2022, 1, 10)},
          {book: "Crime and Punishment", exclusive_shelf: "read", shelves: ["classics"], shelf_positions: {"classics" => 1},
           date_read: Date.new(2022, 2, 2)},
          {book: "A Game of Thrones", exclusive_shelf: "to-read", shelves: ["favorites"], shelf_positions: {"favorites" => 1},
           rating: 3.5},
          {book: "A Clash of Kings", exclusive_shelf: "read", shelves: ["classics"], shelf_positions: {"classics" => 2},
           date_read: Date.new(2020, 7, 7), date_added: Date.new(2020, 6, 6), rating: 5, review_body: "Great<br>book"},
          {book: "Of Mice and Men", exclusive_shelf: "read", date_read: Date.new(2022, 3, 4)},
          {book: "Cannery Row", exclusive_shelf: "to-read", shelves: ["sci-fi"], shelf_positions: {"sci-fi" => 2},
           review_body: "Brief.<br/>Two lines."},
          {book: "A Game of Thrones", exclusive_shelf: "to-read", shelves: ["sci-fi"], shelf_positions: {"sci-fi" => 1}},
          {book: "Crime and Punishment", exclusive_shelf: "read", review_body: "x" * (::Review::MAX_BODY_LENGTH + 1)}
        ].freeze

        MIXED_BEFORE = {
          items: [[:read, "Of Mice and Men", nil]],
          reviews: [["A Clash of Kings", 2, "My own words."]]
        }.freeze

        setup do
          ::Books::ReadingGoals::PurgeCachedPagesJob.stubs(:perform_async)
        end

        def new_user(label)
          library_user(label)
        end

        # LIBRARY_SEED=123 reruns that one seed alone.
        def single_seed
          Integer(ENV["LIBRARY_SEED"]) if ENV["LIBRARY_SEED"].present?
        end

        def settled_import(user, library)
          import = build_library(user: user, spec: library[:rows], before: library[:before])
          settle_rows(import, (1..library[:rows].size).to_a)
          import
        end

        def saved_by(library)
          user = new_user("judge")
          import = settled_import(user, library)
          yield import
          library_snapshot(user, import)
        end

        test "a mixed library is written as today's single save writes it" do
          user = new_user("golden")
          import = settled_import(user, {rows: MIXED, before: MIXED_BEFORE})

          WriteLibrary.call(import: import)

          created = Time.utc(2026, 9, 1, 12)
          earlier = Time.utc(2026, 8, 2, 12)
          expected = {
            lists: [
              ["Books I Want to Read", [["A Game of Thrones", 1, nil, created], ["Cannery Row", 2, nil, created]]],
              ["Books I'm Reading", []],
              ["Books I've Read", [
                ["Of Mice and Men", 1, Date.new(2022, 3, 4), earlier],
                ["War and Peace", 2, Date.new(2021, 6, 2), Time.utc(2021, 1, 1)],
                ["Crime and Punishment", 3, Date.new(2022, 2, 2), created],
                ["A Clash of Kings", 4, Date.new(2020, 7, 7), Time.utc(2020, 6, 6)]
              ]],
              ["My Favorite Books", []],
              ["classics", [
                ["Crime and Punishment", 1, nil, created],
                ["A Clash of Kings", 2, nil, Time.utc(2020, 6, 6)],
                ["War and Peace", 3, nil, Time.utc(2021, 1, 1)]
              ]],
              ["favorites", [["A Game of Thrones", 1, nil, created]]],
              # A game of thrones was listed second in the file and ranked first.
              ["sci fi", [["A Game of Thrones", 1, nil, created], ["Cannery Row", 2, nil, created]]]
            ],
            # No review for Crime and Punishment: its winning row was over-long.
            reviews: [
              ["A Clash of Kings", BigDecimal(2), "My own words.", earlier],
              ["A Game of Thrones", BigDecimal("3.5"), nil, created],
              ["Cannery Row", nil, "Brief.\nTwo lines.", created],
              ["War and Peace", BigDecimal(4), nil, Time.utc(2021, 6, 2)]
            ],
            rows: [
              [1, "applied", nil, nil], [2, "applied", nil, nil], [3, "applied", nil, nil], [4, "applied", nil, nil],
              [5, "applied", nil, nil], [6, "applied", nil, nil], [7, "skipped", "already on your lists", nil],
              [8, "applied", nil, nil], [9, "applied", nil, nil],
              [10, "applied", nil, "review not imported: Body is too long (maximum is 25000 characters)"]
            ],
            recorded: [
              ["A Clash of Kings", false, ["Books I've Read", "classics"]],
              ["A Game of Thrones", true, ["Books I Want to Read", "favorites", "sci fi"]],
              ["Cannery Row", true, ["Books I Want to Read", "sci fi"]],
              ["Crime and Punishment", false, ["Books I've Read", "classics"]],
              ["Of Mice and Men", false, []],
              ["War and Peace", true, ["Books I've Read", "classics"]]
            ]
          }
          assert_equal expected, library_snapshot(user, import)
        end

        test "the single-pass copy writes the same mixed library" do
          golden = saved_by({rows: MIXED, before: MIXED_BEFORE}) { |import| WriteLibrary.call(import: import) }
          copy = saved_by({rows: MIXED, before: MIXED_BEFORE}) { |import| SinglePassLibrary.call(import: import) }

          assert_equal golden, copy
        end

        test "a second list with the same name changes the snapshot" do
          user = new_user("twins")
          import = settled_import(user, {rows: [{book: "Cannery Row", exclusive_shelf: "read"}], before: {}})
          WriteLibrary.call(import: import)
          before = library_snapshot(user, import)

          ::Books::UserList.create!(user: user, list_type: :custom, name: "Books I've Read")

          assert_equal before[:lists].size + 1, library_snapshot(user, import)[:lists].size
        end

        test "random libraries cover the cases the comparison exists for" do
          skip "a single seed was asked for" if single_seed
          seen = Hash.new(0)
          seeds.each do |seed|
            library_features(random_library(random: Random.new(seed))).each { |feature, present| seen[feature] += 1 if present }
          end

          missing = library_features({rows: [], before: {items: [], reviews: []}}).keys - seen.keys
          assert_empty missing, "no library had: #{missing.join(", ")}"
          seen.each { |feature, count| assert_operator count, :>=, seeds.size / 20, "#{feature} in #{count} of #{seeds.size} libraries" }
        end

        SEED_GROUPS.times do |group|
          test "a random library is written as one save writes it (seeds group #{group})" do
            seeds(group).each do |seed|
              library = random_library(random: Random.new(seed))
              expected = saved_by(library) { |import| SinglePassLibrary.call(import: import) }
              actual = saved_by(library) { |import| WriteLibrary.call(import: import) }
              assert_equal expected, actual, "seed #{seed}"
            end
          end
        end

        # Fixed integers, so a failing seed is reproducible; group splits them
        # over test methods, which run in parallel.
        def seeds(group = nil)
          return (group.to_i.zero? ? [single_seed] : []) if single_seed

          all = (1..SEED_COUNT).to_a
          group ? all.select { |seed| seed % SEED_GROUPS == group } : all
        end
      end
    end
  end
end
