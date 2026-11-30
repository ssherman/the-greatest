# frozen_string_literal: true

module Api
  module V1
    module Books
      module My
        # The token holder's own rankings: GET lists them, GET :id shows one with
        # its whole penalty catalogue, POST creates, PATCH changes, DELETE removes.
        # `settings` and `penalties` in a body are CHANGES on top of the starting
        # point (the official ranking for a create, the ranking's current state
        # for an update), never a complete set. Order of refusals: policy (403),
        # ranking (404), body (400), unknown fields and penalties (422), lists
        # (404), model rules and the five-ranking cap (422). Nothing is written
        # on any refusal.
        #
        # Every model reference is root-anchored (::Books::…): inside this module
        # a bare Books:: resolves to Api::V1::Books:: and raises NameError.
        class RankingConfigurationsController < BaseController
          include ::Api::Rankings

          require_scopes index: "books:read", show: "books:read", create: "books:rankings:write",
            update: "books:rankings:write", destroy: "books:rankings:write"

          CREATE_FIELDS = %w[name description shared start settings penalties exclude_list_ids list_ids].freeze
          UPDATE_FIELDS = %w[name description shared settings penalties].freeze

          def index
            entry = ranking_entry
            relation = ranking_user.ranking_configurations.where(type: entry.ranking_configuration_class)
              .order(created_at: :desc, id: :desc)

            render_page(relation, path: "/api/v1/my/ranking_configurations") do |configs|
              counts = list_counts_for(configs.map(&:id), entry)
              configs.map { |config| MyRankingConfigurationResource.new(config, params: {entry: entry, list_count: counts.fetch(config.id, 0)}).to_h }
            end
          end

          def show
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :show?)

            render json: {data: ranking_json(config)}
          end

          # POST /api/v1/my/ranking_configurations
          def create
            return unless authorize_ranking!(::RankingConfiguration, :create?)

            entry = ranking_entry
            body = json_body
            return bad_body("The body must be a JSON object with name.") if body.nil?

            attributes = common_attributes!(body, name_required: true) or return
            start = body.fetch("start", "official")
            return bad_body("start must be official or scratch") unless %w[official scratch].include?(start)

            unknown = body.keys - CREATE_FIELDS
            return unknown_fields(unknown, CREATE_FIELDS) if unknown.any?

            settings = ranking_settings!(body["settings"]) or return
            changes = penalty_changes!(body["penalties"], entry) or return
            list_field = (start == "official") ? "exclude_list_ids" : "list_ids"
            other_field = (start == "official") ? "list_ids" : "exclude_list_ids"
            return bad_body("#{other_field} does not apply to a #{start} start; use #{list_field}") unless body[other_field].nil?

            list_ids = body[list_field].nil? ? [] : (ranking_list_ids!(body[list_field], list_field) or return)
            active_lists!(list_ids, entry) or return
            penalties = merged_penalties!(official_penalties(entry, start), changes) or return

            result = ::Services::RankingConfigurations::Create.call(
              user: ranking_user, entry: entry, attributes: attributes.merge(settings.symbolize_keys),
              penalties: penalties, start: start.to_sym, seed_lists: true,
              exclude_list_ids: (start == "official") ? list_ids : [], list_ids: (start == "scratch") ? list_ids : []
            )
            return refuse_ranking(result.errors.join(", ")) unless result.success?

            render status: :created, json: {data: ranking_json(result.data.fetch(:ranking_configuration))}
          end

          # PATCH /api/v1/my/ranking_configurations/:id
          def update
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :update?)

            entry = ranking_entry
            body = json_body
            return bad_body("The body must be a JSON object with name, description, shared, settings and/or penalties.") if body.nil? || body.empty?

            attributes = common_attributes!(body, name_required: false) or return
            unknown = body.keys - UPDATE_FIELDS
            return unknown_fields(unknown, UPDATE_FIELDS) if unknown.any?

            settings = ranking_settings!(body["settings"]) or return
            changes = penalty_changes!(body["penalties"], entry) or return

            # The penalty base is read under the row lock and Save writes the
            # whole merged map, so two parallel PATCHes cannot undo each other.
            penalties = result = nil
            config.with_lock do
              penalties = merged_penalties!(penalty_base(config, entry), changes)
              next if penalties.nil?

              result = ::Services::RankingConfigurations::Save.call(
                config: config, entry: entry, attributes: attributes.merge(settings.symbolize_keys), penalties: penalties
              )
              # Save rescues RecordInvalid itself, so inside this transaction a
              # failure after config.save! would otherwise commit the half-write.
              raise ActiveRecord::Rollback unless result.success?
            end
            return if penalties.nil?
            return refuse_ranking(result.errors.join(", ")) unless result.success?

            render json: {data: ranking_json(config.reload)}
          end

          # DELETE /api/v1/my/ranking_configurations/:id -- permanent.
          def destroy
            config = find_my_ranking!(params[:id]) or return
            return unless authorize_ranking!(config, :destroy?)

            body = ranking_json(config)
            config.destroy!

            render json: {data: body}
          end

          private

          # name, description and shared from the body as model attributes, each
          # only when sent; a refused one has rendered its 400 (nil is returned).
          def common_attributes!(body, name_required:)
            attributes = {}
            if name_required || body.key?("name")
              attributes[:name] = ranking_text!(body["name"], "name", max: 255) or return
            end
            if body.key?("description")
              attributes[:description] = ranking_text!(body["description"], "description", max: 1000, allow_nil: true, required: false)
              return if performed?
            end
            if body.key?("shared")
              attributes[:user_shared] = ranking_flag!(body["shared"], "shared")
              return if performed?
            end
            attributes
          end

          # The penalties a new ranking starts with: the official ranking's, or
          # none for a scratch start.
          def official_penalties(entry, start)
            return {} if start == "scratch"

            primary = entry.ranking_configuration_class.constantize.default_primary
            primary ? penalty_base(primary, entry) : {}
          end

          # {config id => active lists feeding it}, one grouped query.
          def list_counts_for(ids, entry)
            return {} if ids.empty?

            ::RankedList.where(ranking_configuration_id: ids).joins(:list)
              .where(lists: {type: entry.list_class, status: ::List.statuses[:active]})
              .group(:ranking_configuration_id).count
          end

          def ranking_json(config)
            entry = ranking_entry
            applied = config.penalty_applications.pluck(:penalty_id, :value).to_h
            penalties = ::RankingConfigurations::Registry.penalties_for(entry).order(:name, :id).map do |penalty|
              {id: penalty.id, name: penalty.name, category: penalty.category, enabled: applied.key?(penalty.id), value: applied[penalty.id]}
            end

            MyRankingConfigurationResource.new(config, with_traits: :full, params: {
              entry: entry,
              list_count: list_counts_for([config.id], entry).fetch(config.id, 0),
              penalties: penalties,
              refreshes_remaining: ::RankingConfigurations::RefreshCap.remaining(ranking_user)
            }).to_h
          end
        end
      end
    end
  end
end
