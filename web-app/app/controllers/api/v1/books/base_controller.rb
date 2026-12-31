# frozen_string_literal: true

module Api
  module V1
    module Books
      # Root-anchored superclass: inside Api::V1::Books a bare BaseController
      # is this class itself.
      class BaseController < ::Api::V1::BaseController
        require_scope "books:read"

        private

        # The configuration id from the PATH only. params[] merges the query
        # string, and ?ranking_configuration_id= would otherwise turn the bare
        # index into the nested one and skip the route's digits-only constraint.
        def nested_configuration_id
          request.path_parameters[:ranking_configuration_id]
        end

        # The configuration an index reads: the one named in the path when the
        # request came in under /ranking_configurations/:ranking_configuration_id,
        # else the site's primary (nil when there is none yet). Addressable ids
        # are those in addressable_configurations: an active global ranking, a
        # member's ranking they shared, or the caller's own. Anyone else's
        # private ranking, an archived one, or the authors configuration is a
        # 404, never a 403 (spec D3). Runs before Api::Page parses the page
        # params, so a missing parent is a 404 even when the page is also bad.
        #
        # This is the *books* configuration -- the authors ranking has its own
        # primary and must not use this helper.
        def ranking_configuration
          if (id = nested_configuration_id)
            addressable_configurations.find(id)
          else
            ::Books::RankingConfiguration.default_primary
          end
        end

        # Rankings a ranking-id read may address: active global ones, plus
        # user-owned ones that are shared or belong to the token's user. An app
        # guest has no user, so it gets the global and shared ones only. STI
        # keeps music and the authors ranking out without a type predicate.
        def addressable_configurations
          scope = ::Books::RankingConfiguration.active
          member_rankings = scope.user_specific.where(user_shared: true)
          if (user = current_principal.user)
            member_rankings = member_rankings.or(scope.user_specific.where(user_id: user.id))
          end

          scope.global.where.not(id: hidden_year_ranking_ids).or(member_rankings)
        end

        # Year rankings with no active list or no ranked book yet: not public.
        def hidden_year_ranking_ids
          ::Books::RankingConfiguration.year_rankings
            .where.not(id: ::Books::RankingConfiguration.public_year_rankings.reorder(nil).select(:id)).select(:id)
        end

        # The base path for a collection's `links`: the nested form when the
        # request came in nested, so a client paging a configuration's books
        # stays on that configuration.
        def collection_path(suffix)
          if (id = nested_configuration_id)
            "/api/v1/ranking_configurations/#{id}/#{suffix}"
          else
            "/api/v1/#{suffix}"
          end
        end

        # The live category a public slug names: an active books category, or
        # the target of a merged / renamed one. A deleted, unmerged category
        # names nothing -- 404, never a leak.
        def public_category!(slug)
          ::Books::CategorySlugResolver.call(slug) ||
            raise(ActiveRecord::RecordNotFound.new(nil, "Books::Category"))
        end

        # The list items the API serves and counts: rows whose listable is a
        # Books::Book that exists -- importers can leave listable_id null,
        # write another listable_type, or leave an id whose book is gone -- or
        # whose book is a provisional import (Goodreads import spec §9).
        # Filtering in the relation rather than in the serializer keeps
        # total_count, per_page and the rows consistent (spec D6), and
        # item_counts_for uses the same predicate, defined once in
        # Books::BookListingsQuery.catalog_book_items, so a list's item_count
        # always equals its /items total_count.
        def book_items(scope)
          ::Books::BookListingsQuery.catalog_book_items(scope)
        end

        # {list_id => [{id:, name:}, ...]} of each list's own static penalty
        # tags, name order, in one query. Every requested id is a key; an
        # untagged list maps to [].
        def penalty_tags_for(list_ids)
          tags = list_ids.index_with { [] }
          return tags if list_ids.empty?

          ::ListPenalty.where(list_id: list_ids).joins(:penalty).merge(::Penalty.books_catalogue)
            .order("penalties.name", "penalties.id")
            .pluck(:list_id, "penalties.id", "penalties.name")
            .each { |list_id, id, name| tags[list_id] << {id: id, name: name} }
          tags
        end

        # {list_id => item_count} in one grouped query for a page of lists, and
        # none at all for an empty page. A list with no served items has no
        # key -- callers fetch with a default of 0.
        def item_counts_for(list_ids)
          ::Books::BookListingsQuery.item_counts(list_ids)
        end
      end
    end
  end
end
