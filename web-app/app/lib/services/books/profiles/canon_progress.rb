module Services
  module Books
    module Profiles
      # How much of the main ranking's top 100, 250, 500 and 1,000 a reader has
      # read, and how that compares with other readers.
      #
      # The reader's own counts are live: one query, intersected in Ruby with at
      # most 1,000 ranked ids, so marking a book read shows at once. The percentile
      # needs every comparison reader's counts. That query reads every Read-list
      # item (about 670 ms on a production restore: 3.3 million items, 21,817
      # comparison readers) and grows with the reader base, so only its result,
      # a histogram per tier (books read in the tier → number of readers), is
      # cached for an hour. Production's Rails.cache is a per-container file
      # store, so each container pays for it at most once an hour. The histogram is a few
      # hundred integers whatever the number of readers, and a percentile that
      # is an hour old is indistinguishable from a fresh one. A per-reader table
      # refreshed by a job would buy nothing more but a leaderboard nobody asked
      # for.
      class CanonProgress
        TIERS = [100, 250, 500, 1000].freeze
        # Readers with fewer books on their Read list are not compared: most of
        # the accounts that have a Read list have an empty or near-empty one,
        # and counting them would put almost everyone near the top.
        COMPARISON_MIN_BOOKS = 10
        CACHE_TTL = 1.hour
        MAX_PERCENTILE = 99

        Result = Struct.new(:success?, :data, :errors, keyword_init: true)
        # size: books in the tier; read: how many of them the reader has read;
        # percentile: Integer 1..99, or nil when there is nothing to say.
        Tier = Struct.new(:size, :read, :percentile, keyword_init: true) do
          def complete? = read == size
        end
        Data = Struct.new(:tiers, keyword_init: true) do
          def any_read? = tiers.any? { |tier| tier.read.positive? }
        end

        def self.call(user:, tiers: TIERS, min_books: COMPARISON_MIN_BOOKS)
          new(user: user, tiers: tiers, min_books: min_books).call
        end

        def initialize(user:, tiers:, min_books:)
          @user = user
          @tiers = tiers.sort
          @min_books = min_books
        end

        def call
          Result.new(success?: true, data: build, errors: [])
        end

        private

        attr_reader :user, :tiers, :min_books

        def build
          return if ranking.nil?

          sizes = tiers.select { |size| ranked_ids.size >= size }
          return if sizes.empty?

          read_ids = own_read_ids
          counts = histogram(sizes)
          Data.new(tiers: sizes.map do |size|
            read = (ranked_ids.first(size) & read_ids).size
            Tier.new(size: size, read: read, percentile: percentile(read, counts[size] || {}))
          end)
        end

        def ranking
          @ranking ||= ::Books::RankingConfiguration.default_primary
        end

        # Position, not the raw rank value, decides the tier, so tied ranks at
        # a boundary cannot make a tier larger than its size.
        def ranked_ids
          @ranked_ids ||= ranked_items.limit(tiers.max).pluck(:item_id)
        end

        def ranked_items
          RankedItem.where(ranking_configuration: ranking, item_type: "Books::Book")
            .where.not(rank: nil).order(:rank, :item_id)
        end

        def own_read_ids
          UserListItem.joins(:user_list)
            .where(user_lists: {user_id: user.id, type: "Books::UserList", list_type: read_list_type})
            .where(listable_type: "Books::Book", listable_id: ranked_ids)
            .pluck(:listable_id)
        end

        def percentile(read, counts)
          total = counts.values.sum
          return if read.zero? || total.zero?

          below = counts.sum { |hits, readers| (hits < read) ? readers : 0 }
          value = [below * 100 / total, MAX_PERCENTILE].min
          value if value >= 1
        end

        # {size => {books read in the tier => readers}}, every comparison reader
        # included, those with none of the tier read under 0.
        #
        # A failed query hides the percentile rather than failing the profile
        # page; the rescue sits outside the fetch so the failure is not cached.
        def histogram(sizes)
          key = ["books-profile-canon-histogram", ranking.id, sizes, min_books]
          Rails.cache.fetch(key, expires_in: CACHE_TTL) do
            rows = ActiveRecord::Base.connection.select_rows(histogram_sql(sizes))
            rows.each_with_object({}) do |(size, hits, readers), result|
              (result[size.to_i] ||= {})[hits.to_i] = readers.to_i
            end
          end
        rescue ActiveRecord::ActiveRecordError => error
          Rails.logger.error("[Books::Profiles::CanonProgress] histogram failed: #{error.class}: #{error.message}")
          {}
        end

        # One sequential pass over Read-list items, hash-joined to the tier
        # books. Starting from the ranked books instead (index lookups per
        # book) touched 1.9 million list items of every type at random and took
        # 3.6 s on a production restore.
        def histogram_sql(sizes)
          sizes = sizes.map { |size| Integer(size) }
          tier_counts = sizes.each_with_index.map do |size, index|
            "COUNT(tier_books.position) FILTER (WHERE tier_books.position <= #{size}) AS hits_#{index}"
          end
          hits_columns = sizes.each_index.map { |index| "readers.hits_#{index}" }

          ActiveRecord::Base.sanitize_sql_array([<<~SQL, ranking.id, sizes.max, read_list_type, min_books])
            WITH tier_books AS (
              SELECT item_id, ROW_NUMBER() OVER (ORDER BY rank, item_id) AS position
              FROM ranked_items
              WHERE ranking_configuration_id = ? AND item_type = 'Books::Book' AND rank IS NOT NULL
              ORDER BY rank, item_id
              LIMIT ?
            ),
            readers AS (
              SELECT user_list_items.user_list_id, #{tier_counts.join(", ")}
              FROM user_list_items
              JOIN user_lists ON user_lists.id = user_list_items.user_list_id
              LEFT JOIN tier_books ON tier_books.item_id = user_list_items.listable_id
              WHERE user_lists.type = 'Books::UserList' AND user_lists.list_type = ?
                AND user_list_items.listable_type = 'Books::Book'
              GROUP BY user_list_items.user_list_id
              HAVING COUNT(*) >= ?
            )
            SELECT tiers.size, tiers.hits, COUNT(*)
            FROM readers
            CROSS JOIN LATERAL unnest(ARRAY[#{sizes.join(", ")}], ARRAY[#{hits_columns.join(", ")}]) AS tiers(size, hits)
            GROUP BY tiers.size, tiers.hits
          SQL
        end

        def read_list_type
          ::Books::UserList.list_types[:read]
        end
      end
    end
  end
end
