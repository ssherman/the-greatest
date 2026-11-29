# frozen_string_literal: true

module Search
  module Books
    module Search
      class BookGeneral < ::Search::Base::Search
        def self.index_name
          ::Search::Books::BookIndex.index_name
        end

        def self.call(text, options = {})
          return empty_response if text.blank?

          min_score = options[:min_score] || 1
          size = options[:size] || 10
          from = options[:from] || 0
          book_kind = options.fetch(:book_kind, "standalone")
          include_provisional = options.fetch(:include_provisional, false)

          query_definition = build_query_definition(text, min_score, size, from, book_kind, include_provisional: include_provisional)

          Rails.logger.debug { "Book search query: #{query_definition.inspect}" }

          response = search(query_definition)
          extract_hits_with_scores(response)
        end

        def self.build_query_definition(text, min_score, size, from, book_kind = "standalone", include_provisional: false)
          cleaned_text = ::Search::Shared::Utils.normalize_search_text(text)

          should_clauses = [
            ::Search::Shared::Utils.build_match_phrase_query("title", cleaned_text, boost: 10.0),
            ::Search::Shared::Utils.build_term_query("title.keyword", cleaned_text.downcase, boost: 9.0),
            ::Search::Shared::Utils.build_match_query("title", cleaned_text, boost: 8.0, operator: "and"),
            ::Search::Shared::Utils.build_match_query("alternate_titles", cleaned_text, boost: 7.0),
            ::Search::Shared::Utils.build_match_phrase_query("author_names", cleaned_text, boost: 6.0),
            ::Search::Shared::Utils.build_match_query("author_names", cleaned_text, boost: 5.0, operator: "and"),
            ::Search::Shared::Utils.build_match_query("subtitle", cleaned_text, boost: 4.0, operator: "and"),
            title_and_author_query(cleaned_text)
          ]

          {
            min_score: min_score,
            size: size,
            from: from,
            query: rank_boosted(::Search::Shared::Utils.build_bool_query(
              should: should_clauses,
              filter: book_kind.nil? ? [] : [{term: {book_kind: book_kind}}],
              must_not: include_provisional ? [] : [::Search::Books::BookIndex::EXCLUDE_PROVISIONAL],
              minimum_should_match: 1
            ))
          }
        end

        # Multiplies a ranked book's score by 1 + RANK_BOOST_WEIGHT * a gauss decay on its
        # rank: about 1.25 at #1, 1.12 at #10,000, nearly 1 past #30,000. Unranked books
        # get exactly 1. It settles near-ties (a ranked novel and an unranked book of the
        # same title) without outweighing a better text match. Measured on production's
        # index (2026-11-29, ~34,000 queries): the ranked book of a title shared with an
        # unranked one came first 83% of the time instead of 14%, and searches aimed at
        # unranked books (the admin tools' case) lost at most one place in ~2% of queries,
        # with the share found in the top 10 unchanged. A scale of 2,000 reached only 40%
        # on shared titles; a weight of 0.5 cost unranked searches more for no gain.
        RANK_BOOST_WEIGHT = 0.25
        RANK_BOOST_SCALE = 10_000

        def self.rank_boosted(query)
          {
            function_score: {
              query: query,
              functions: [
                {
                  filter: {exists: {field: "ranked_position"}},
                  gauss: {ranked_position: {origin: 1, scale: RANK_BOOST_SCALE, decay: 0.5}},
                  weight: RANK_BOOST_WEIGHT
                },
                {weight: 1}
              ],
              score_mode: "sum",
              boost_mode: "multiply"
            }
          }
        end

        # A query that names the title and the author ("Howl Ginsberg", "Toni Morrison
        # Beloved"). Every clause above matches the whole query against one field, so
        # without this one such a query only hit books whose alternate titles happened
        # to hold a word of it. Measured on production's index (2026-11-29, the top
        # 1,000 ranked books): title + author found the book first 24% of the time
        # before and 93% after, with title-only searches unchanged.
        def self.title_and_author_query(text)
          {multi_match: {query: text, fields: ["title", "author_names"], type: "cross_fields", operator: "and", boost: 6.0}}
        end

        def self.empty_response
          []
        end

        private_class_method :title_and_author_query, :rank_boosted, :empty_response
      end
    end
  end
end
