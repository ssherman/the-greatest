# frozen_string_literal: true

module Services
  module Books
    module Countries
      # Runs the reviewed cleanup map: every merge in the file's order, then every deletion.
      # A dry run (the default) writes nothing and reports what would happen. A slug that is
      # not in the database is skipped (already done, or not in this environment). Refuses to
      # start when a survivor a pending action needs does not exist. Safe to re-run.
      class Cleanup
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        def self.call(map: CleanupMap.load, apply: false)
          new(map: map, apply: apply).call
        end

        def initialize(map:, apply: false)
          @map = map
          @apply = apply
        end

        def call
          countries = ::Books::Country.where(slug: all_slugs).index_by(&:slug)
          errors = missing_survivors(countries)
          return Result.new(success?: false, data: nil, errors: errors) if errors.any?

          actions = []
          skipped = []
          touched = []

          @map.merges.each do |slug, into_slug|
            country = countries[slug]
            next skipped << slug unless country
            into = countries.fetch(into_slug)
            actions << {slug: slug, action: :merge, into: into_slug, books: country.book_countries.count, authors: country.author_countries.count, saved_searches: SavedSearchIds.count(country.id)}
            if @apply
              merged = step { Merge.call(from: country, into: into) }
              return failure(slug, merged, touched) unless merged.success?
            end
          end

          @map.deletions.each do |slug, to_slugs|
            country = countries[slug]
            next skipped << slug unless country
            targets = to_slugs.map { |s| countries.fetch(@map.survivor_slug(s) || s) }
            actions << {slug: slug, action: :delete, into: targets.map(&:slug), books: country.book_countries.count, authors: country.author_countries.count, saved_searches: SavedSearchIds.count(country.id)}
            if @apply
              deleted = step { Delete.call(country: country, authors_to: targets) }
              return failure(slug, deleted, touched) unless deleted.success?
              touched.concat(deleted.data[:book_ids])
            else
              touched.concat(country.book_countries.pluck(:book_id))
            end
          end

          Result.new(success?: true, data: {actions: actions, skipped: skipped, book_ids_left_without_origin: left_without_origin(touched.uniq)}, errors: [])
        end

        private

        # Each Merge/Delete commits on its own, so an exception in a later step (a deadlock, a
        # constraint) must not escape: the steps before it are already written, and a re-run
        # skips them, so the orphan ids collected so far would be lost. It becomes a failed
        # step instead and goes through `failure` with those ids.
        def step
          yield
        rescue => e
          Result.new(success?: false, data: nil, errors: ["#{e.class}: #{e.message}"])
        end

        # The orphan ids collected before the failing step ride along, so a partial run does
        # not lose the books it already left without an origin.
        def failure(slug, result, touched)
          ids = touched.uniq.sort
          message = "#{slug}: #{result.errors.join(", ")}"
          message += " (book ids already touched: #{ids.join(",")})" if ids.any?
          Result.new(success?: false, data: {book_ids_touched: ids}, errors: [message])
        end

        def all_slugs
          (@map.merges.keys + @map.merges.values + @map.deletions.keys + @map.deletions.values.flatten +
            @map.deletions.values.flatten.filter_map { @map.survivor_slug(it) }).uniq
        end

        def missing_survivors(countries)
          needed = @map.merges.filter_map { |from, into| [into, from] if countries.key?(from) }
          @map.deletions.each do |slug, to|
            next unless countries.key?(slug)
            to.each { |s| needed << [@map.survivor_slug(s) || s, slug] }
          end
          needed.reject { |survivor, _| countries.key?(survivor) }
            .map { |survivor, from| "survivor country #{survivor} (needed by #{from}) does not exist" }.uniq
        end

        # Books that lost a link in this run and have no origin row now. In a dry run nothing
        # was removed yet, so a book is counted when every link it has is to a deleted country.
        def left_without_origin(book_ids)
          return [] if book_ids.empty?
          if @apply
            with_rows = ::Books::BookCountry.where(book_id: book_ids).distinct.pluck(:book_id)
          else
            doomed = ::Books::Country.where(slug: @map.deletions.keys).select(:id)
            with_rows = ::Books::BookCountry.where(book_id: book_ids).where.not(country_id: doomed).distinct.pluck(:book_id)
          end
          (book_ids - with_rows).sort
        end
      end
    end
  end
end
