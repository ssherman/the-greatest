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
        include GoodreadsImportHelper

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
          {book: "Crime and Punishment", exclusive_shelf: "read", review_body: "x" * (::Review::MAX_BODY_LENGTH + 1)},
          # Nobody reviewed this book, and the text is blank once sanitised: it wins and leaves its error.
          {book: "Of Mice and Men", exclusive_shelf: "read", review_body: "<br/>"}
        ].freeze

        MIXED_BEFORE = {
          items: [[:read, "Of Mice and Men", nil]],
          reviews: [["A Clash of Kings", 2, "My own words."]]
        }.freeze

        MIXED_CREATED = Time.utc(2026, 9, 1, 12)
        MIXED_EARLIER = Time.utc(2026, 8, 2, 12)

        # What one save writes for MIXED over MIXED_BEFORE, in literal values.
        MIXED_EXPECTED = {
          lists: [
            ["Books I Want to Read", [["A Game of Thrones", 1, nil, MIXED_CREATED], ["Cannery Row", 2, nil, MIXED_CREATED]]],
            ["Books I'm Reading", []],
            ["Books I've Read", [
              ["Of Mice and Men", 1, Date.new(2022, 3, 4), MIXED_EARLIER],
              ["War and Peace", 2, Date.new(2021, 6, 2), Time.utc(2021, 1, 1)],
              ["Crime and Punishment", 3, Date.new(2022, 2, 2), MIXED_CREATED],
              ["A Clash of Kings", 4, Date.new(2020, 7, 7), Time.utc(2020, 6, 6)]
            ]],
            ["My Favorite Books", []],
            ["classics", [
              ["Crime and Punishment", 1, nil, MIXED_CREATED],
              ["A Clash of Kings", 2, nil, Time.utc(2020, 6, 6)],
              ["War and Peace", 3, nil, Time.utc(2021, 1, 1)]
            ]],
            ["favorites", [["A Game of Thrones", 1, nil, MIXED_CREATED]]],
            # A game of thrones was listed second in the file and ranked first.
            ["sci fi", [["A Game of Thrones", 1, nil, MIXED_CREATED], ["Cannery Row", 2, nil, MIXED_CREATED]]]
          ],
          # No review for Crime and Punishment (its winning row was over-long) nor for Of Mice and Men (blank once sanitised).
          reviews: [
            ["A Clash of Kings", BigDecimal(2), "My own words.", MIXED_EARLIER],
            ["A Game of Thrones", BigDecimal("3.5"), nil, MIXED_CREATED],
            ["Cannery Row", nil, "Brief.\nTwo lines.", MIXED_CREATED],
            ["War and Peace", BigDecimal(4), nil, Time.utc(2021, 6, 2)]
          ],
          rows: [
            [1, "applied", nil, nil], [2, "applied", nil, nil], [3, "applied", nil, nil], [4, "applied", nil, nil],
            [5, "applied", nil, nil], [6, "applied", nil, nil], [7, "skipped", "already on your lists", nil],
            [8, "applied", nil, nil], [9, "applied", nil, nil],
            [10, "applied", nil, "review not imported: Body is too long (maximum is 25000 characters)"],
            [11, "skipped", "already on your lists", "review not imported: A review needs a rating or some text"]
          ],
          recorded: [
            ["A Clash of Kings", false, ["Books I've Read", "classics"]],
            ["A Game of Thrones", true, ["Books I Want to Read", "favorites", "sci fi"]],
            ["Cannery Row", true, ["Books I Want to Read", "sci fi"]],
            ["Crime and Punishment", false, ["Books I've Read", "classics"]],
            ["Of Mice and Men", false, []],
            ["War and Peace", true, ["Books I've Read", "classics"]]
          ]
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

        # What one save leaves, by the frozen copy of today's class.
        def saved_once(library)
          saved_by(library) { |import| SinglePassLibrary.call(import: import) }
        end

        # The rows settle a few at a time, in the order given, and the library
        # is saved after each piece: by limit (1, 2 or all ready books, again
        # until nothing is taken) and now and then once more with nothing new.
        def saved_in_pieces(library, random:)
          user = new_user("pieces")
          import = build_library(user: user, spec: library[:rows], before: library[:before])
          numbers = (1..library[:rows].size).to_a.shuffle(random: random)
          # Resolving, as the import is while its books settle: a row whose
          # edition has no book yet is not given up on until it is writing.
          import.update_columns(status: ::Books::GoodreadsImport.statuses.fetch(:resolving))
          until numbers.empty?
            settle_rows(import, numbers.shift(random.rand(1..5)))
            save_ready(import, random)
            assert_nothing_pending(import)
          end
          import.update_columns(status: ::Books::GoodreadsImport.statuses.fetch(:writing))
          assert_equal 0, WriteLibrary.call(import: import).data[:books], "the final save in writing found books still to save"
          assert FinishLibrary.call(import: import).success?
          library_snapshot(user, import)
        end

        # A piece saved while resolving must leave nothing settled unsaved, or
        # the comparison would pass on the last call alone.
        def assert_nothing_pending(import)
          pending = import.rows.pending.joins(:goodreads_edition).where.not(books_goodreads_editions: {book_id: nil}).count
          assert_equal 0, pending, "rows on settled editions are still pending after a save"
        end

        def save_ready(import, random)
          limit = [nil, nil, 1, 2].sample(random: random)
          loop do
            took = WriteLibrary.call(import: import, limit: limit).data[:books]
            break if took.zero? || limit.nil?
          end
          WriteLibrary.call(import: import) if random.rand < 0.3
        end

        def snapshot_after_pieces(rows, size:)
          user = new_user("sized")
          import = build_library(user: user, spec: rows, before: MIXED_BEFORE)
          import.update_columns(status: ::Books::GoodreadsImport.statuses.fetch(:resolving))
          (1..rows.size).each_slice(size) do |numbers|
            settle_rows(import, numbers)
            WriteLibrary.call(import: import)
            assert_nothing_pending(import)
          end
          import.update_columns(status: ::Books::GoodreadsImport.statuses.fetch(:writing))
          assert_equal 0, WriteLibrary.call(import: import).data[:books], "the final save in writing found books still to save"
          assert FinishLibrary.call(import: import).success?
          library_snapshot(user, import)
        end

        # The real jobs, with only the finder's outside services stubbed. Two of
        # MIXED's books wait for their Goodreads page; the rest are cached.
        WAITING_TITLES = ["Cannery Row", "A Game of Thrones"].freeze

        def mixed_csv
          ids = {}
          rows = MIXED.map do |entry|
            title = entry.fetch(:book)
            id = ids[title] ||= 76_000_000 + ids.size
            cached = !WAITING_TITLES.include?(title)
            if cached && !::Books::GoodreadsEdition.exists?(goodreads_book_id: id)
              goodreads_edition(title: title, primary_author: "Judge Author", goodreads_book_id: id,
                book: library_book(title), resolution: :matched, resolved_at: Time.current)
            elsif !cached && !::Books::GoodreadsEdition.exists?(goodreads_book_id: id)
              goodreads_edition(title: title, primary_author: "Judge Author", goodreads_book_id: id)
            end
            export_row(entry, id, title)
          end
          [goodreads_csv(*rows), ids.slice(*WAITING_TITLES).values]
        end

        def export_row(entry, id, title)
          positions = entry.fetch(:shelf_positions, {}).map { |shelf, position| "#{shelf} (##{position})" }.join(", ")
          {"Book Id" => id.to_s, "Title" => title, "Author" => "Judge Author", "Exclusive Shelf" => entry[:exclusive_shelf],
           "Bookshelves" => (entry[:shelves] || []).join(", "), "Bookshelves with positions" => positions,
           "Date Read" => entry[:date_read]&.strftime("%Y/%m/%d"), "Date Added" => entry[:date_added]&.strftime("%Y/%m/%d"),
           "My Rating" => entry[:rating]&.to_s, "My Review" => entry[:review_body]}
        end

        def upload_mixed(user, csv)
          user.goodreads_imports.create!(status: :queued).tap do |import|
            import.file.attach(io: StringIO.new(csv), filename: "export.csv", content_type: "text/csv", identify: false)
          end
        end

        # A page that backs the edition, as the fetch job leaves it, then the
        # settle job the fetch queues.
        def goodreads_answers(goodreads_book_id)
          edition = ::Books::GoodreadsEdition.find_by!(goodreads_book_id: goodreads_book_id)
          goodreads_page(goodreads_book_id: goodreads_book_id, title: edition.title, authors: [["Judge Author", "Author"]])
          ::Books::Goodreads::SettleEditionsJob.new.perform(goodreads_book_id)
        end

        def with_a_slice_of_one_edition
          settings = Rails.application.config.x.goodreads_imports
          was = settings.run_slice
          settings.run_slice = 0
          yield
        ensure
          settings.run_slice = was
        end

        def whole_import_setup
          stub_resolution_services
          ::Books::PurgeShowPagesJob.stubs(:perform_async)
          travel_to MIXED_CREATED
          user = new_user("whole")
          ::Services::UserLists::EnsureDefaults.call(user: user, domain: :books, existing: [])
          build_existing_library(user, MIXED_BEFORE)
          user
        end

        test "a mixed library is written as today's single save writes it" do
          user = new_user("golden")
          import = settled_import(user, {rows: MIXED, before: MIXED_BEFORE})

          WriteLibrary.call(import: import)
          FinishLibrary.call(import: import)

          assert_equal MIXED_EXPECTED, library_snapshot(user, import)
        end

        test "the single-pass copy writes the same mixed library" do
          golden = saved_by({rows: MIXED, before: MIXED_BEFORE}) { |import| WriteLibrary.call(import: import) && FinishLibrary.call(import: import) }
          copy = saved_by({rows: MIXED, before: MIXED_BEFORE}) { |import| SinglePassLibrary.call(import: import) }

          assert_equal golden, copy
        end

        test "the mixed file run whole, a slice of one edition at a time with two books waiting for Goodreads, ends as the literal library" do
          user = whole_import_setup
          csv, waiting_ids = mixed_csv
          import = upload_mixed(user, csv)

          with_a_slice_of_one_edition { ::Books::Goodreads::RunImportJob.new.perform(import.id) }

          # The books that were ready are on the lists while two still wait.
          assert_equal "verifying", import.reload.status
          read = ::Books::UserList.find_by(user: user, name: "Books I've Read").user_list_items.map { |item| item.listable.title }
          assert_includes read, "War and Peace"
          assert_not_includes ::UserListItem.where(user_list: ::Books::UserList.where(user: user)).map { |item| item.listable.title }, "Cannery Row"

          waiting_ids.each { |id| goodreads_answers(id) }

          assert_equal "complete", import.reload.status
          assert_equal MIXED_EXPECTED, library_snapshot(user, import)
        end

        test "the same file uploaded again changes nothing and every row is skipped" do
          user = whole_import_setup
          csv, waiting_ids = mixed_csv
          first = upload_mixed(user, csv)
          with_a_slice_of_one_edition { ::Books::Goodreads::RunImportJob.new.perform(first.id) }
          waiting_ids.each { |id| goodreads_answers(id) }
          assert_equal "complete", first.reload.status
          library = library_snapshot(user, first).slice(:lists, :reviews)

          again = upload_mixed(user, csv)
          ::Books::Goodreads::RunImportJob.new.perform(again.id)

          again.reload
          assert_equal "complete", again.status
          assert_equal ["skipped"], again.rows.map(&:outcome).uniq
          assert_equal library, library_snapshot(user, again).slice(:lists, :reviews)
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
              actual = saved_by(library) { |import| WriteLibrary.call(import: import) && FinishLibrary.call(import: import) }
              assert_equal expected, actual, "seed #{seed}"
            end
          end
        end

        [1, 3].each do |size|
          test "the mixed file saved #{size} rows at a time ends as one save" do
            assert_equal MIXED_EXPECTED, snapshot_after_pieces(MIXED, size: size)
          end
        end

        SEED_GROUPS.times do |group|
          test "any library saved in any pieces, in any order, ends as one save (seeds group #{group})" do
            seeds(group).each do |seed|
              random = Random.new(seed)
              library = random_library(random: random)
              assert_equal saved_once(library), saved_in_pieces(library, random: random), "seed #{seed}"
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
