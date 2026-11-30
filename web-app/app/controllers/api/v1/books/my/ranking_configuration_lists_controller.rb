# frozen_string_literal: true

module Api
  module V1
    module Books
      module My
        # What feeds one of the token holder's own rankings, and recalculating it:
        # POST/DELETE .../lists add and remove lists, GET .../available_lists
        # shows the active lists not on it yet, POST .../refresh starts a run.
        #
        # Order of refusals: scope (403), ranking (404), policy (403
        # membership_required), then for a refresh a run already in flight (409),
        # the daily cap (429), and only then the run (202). The cap is the web
        # refresh's own counter (RankingConfigurations::RefreshCap): both sides
        # declare the same scope, name and key, so 20 across the two is the
        # limit. The rate_limit is a before_action, declared AFTER the filter
        # that does the 404/403/409 checks, so a refused request never counts.
        #
        # Every model reference is root-anchored (::Books::…): inside this module
        # a bare Books:: resolves to Api::V1::Books:: and raises NameError.
        class RankingConfigurationListsController < BaseController
          include ::Api::Rankings

          require_scopes create: "books:rankings:write", destroy: "books:rankings:write",
            available: "books:read", refresh: "books:rankings:write"

          MAX_QUERY_LENGTH = 200
          LIST_FIELDS = %w[list_ids].freeze

          before_action :load_ranking_for_refresh, only: :refresh

          rate_limit to: ::RankingConfigurations::RefreshCap::LIMIT, within: ::RankingConfigurations::RefreshCap::WINDOW,
            scope: ::RankingConfigurations::RefreshCap::SCOPE, name: ::RankingConfigurations::RefreshCap::NAME,
            by: -> { current_principal.user.id },
            with: -> { render_refresh_limited },
            store: Rails.application.config.x.rate_limit_store,
            only: :refresh

          # POST /api/v1/my/ranking_configurations/:id/lists
          def create
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :manage_lists?)

            body = json_body
            return bad_body("The body must be a JSON object with list_ids.") if body.nil?

            unknown = body.keys - LIST_FIELDS
            return unknown_fields(unknown, LIST_FIELDS) if unknown.any?

            ids = named_list_ids!(body["list_ids"]) or return
            active_lists!(ids, ranking_entry) or return

            result = ::Services::RankingConfigurations::AddLists.call(config: config, entry: ranking_entry, list_ids: ids)
            render json: {data: ranking_json(config.reload), meta: {added: result.data.fetch(:added)}}
          end

          # DELETE /api/v1/my/ranking_configurations/:id/lists -- list_ids as a
          # JSON array in the body or a comma-separated query string.
          def destroy
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :manage_lists?)

            ids = named_list_ids!(removal_ids_param) or return
            active_lists!(ids, ranking_entry) or return

            result = ::Services::RankingConfigurations::RemoveLists.call(config: config, list_ids: ids)
            render json: {data: ranking_json(config.reload), meta: {removed: result.data.fetch(:removed)}}
          end

          # GET /api/v1/my/ranking_configurations/:id/available_lists
          def available
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :manage_lists?)

            query = text_param!(:q, required: false, max_length: MAX_QUERY_LENGTH)
            relation = ranking_entry.list_class.constantize.where(status: :active)
              .where.not(id: config.ranked_lists.select(:list_id))
            relation = relation.search_text(query) if query
            relation = relation.order(:name, :id)

            render_page(relation, path: "/api/v1/my/ranking_configurations/#{config.id}/available_lists", query: {q: query}.compact) do |lists|
              ids = lists.map(&:id)
              counts = item_counts_for(ids)
              tags = penalty_tags_for(ids)
              lists.map do |list|
                ::Api::V1::Books::ListResource.new(list, params: {weight: nil, item_count: counts.fetch(list.id, 0), penalty_tags: tags.fetch(list.id)}).to_h
              end
            end
          end

          # POST /api/v1/my/ranking_configurations/:id/refresh
          def refresh
            result = ::Services::RankingConfigurations::RequestRefresh.call(config: @ranking)

            if result.success?
              render status: :accepted, json: {data: ranking_json(@ranking.reload)}
            elsif result.data[:reason] == :already_running
              render_already_running
            else
              render_problem(::Api::Problem.new(:service_unavailable, detail: result.errors.to_sentence))
            end
          end

          private

          # The 404 and 403 rules, then the in-flight 409. Runs ahead of the
          # rate limit so none of the three spends a refresh.
          def load_ranking_for_refresh
            @ranking = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(@ranking, :refresh?)

            render_already_running unless @ranking.refresh_claimable?
          end

          def render_already_running
            render_problem(::Api::Problem.new(:conflict, detail: ::Services::RankingConfigurations::RequestRefresh::ALREADY_RUNNING))
          end

          def render_refresh_limited
            response.headers["Retry-After"] = ::RankingConfigurations::RefreshCap::WINDOW.to_i.to_s
            render_problem(::Api::Problem.new(:rate_limited,
              detail: "You can recalculate your rankings #{::RankingConfigurations::RefreshCap::LIMIT} times in 24 hours, and all of them are used. Try again later."))
          end

          # 1..ranking_lists_batch_max ids. Renders the 400 and returns nil.
          def named_list_ids!(raw)
            ids = ranking_list_ids!(raw, "list_ids") or return
            if ids.empty?
              bad_body("list_ids must name at least one list")
              return
            end

            ids
          end

          # The ids to remove: the body's array, or "1,2,3" from the query.
          def removal_ids_param
            raw = params[:list_ids]
            return raw.to_a if raw.is_a?(Array)
            return raw unless raw.is_a?(String)

            pieces = raw.split(",").map(&:strip)
            (pieces.all? { |piece| piece.match?(/\A[1-9]\d*\z/) }) ? pieces.map(&:to_i) : raw
          end
        end
      end
    end
  end
end
