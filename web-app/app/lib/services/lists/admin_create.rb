# frozen_string_literal: true

module Services
  module Lists
    # Creates a books list for an admin's AI agent (the admin API's create_admin_list)
    # on one global books ranking, with its audit already open for the caller.
    #
    # The list is saved `unapproved` so rankings and the public pages ignore it, and
    # carries activate_after_audit: true. That marker tells a verified finish_list_audit
    # to activate the list, which is the only way an agent-created list becomes live.
    # It also starts with items_need_revision true: a new list has no rows, so it cannot match
    # its source, and only a verified finish with rows_match_source: true clears the flag.
    # A list created in the admin UI never has the marker, so finishing an audit on it
    # leaves its status alone. See
    # docs/superpowers/specs/2026-12-03-admin-mcp-create-lists-design.md.
    #
    # attrs is a String-keyed Hash, already typed by the caller, whose keys are a
    # subset of AdminUpdate::FIELDS (others are ignored). A nil estimated_quality
    # stores 0, as AdminUpdate does. Nothing is written on failure: the list, its
    # ranked_list and its audit are created in one transaction.
    class AdminCreate
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      def self.call(attrs:, ranking_configuration_id:, user:)
        attrs = attrs.to_h.stringify_keys.slice(*AdminUpdate::FIELDS)
        year = attrs["covered_year"]
        if year.present?
          ranking = ::Books::RankingConfiguration.year_ranking_for(year)
          if ranking && ranking_configuration_id.present? && ranking_configuration_id.to_i != ranking.id
            return failure(["lists covering #{year} go on #{ranking.name} (id #{ranking.id}); leave ranking_configuration_id out"])
          end
        else
          ranking = ::Books::RankingConfiguration.find_by(id: ranking_configuration_id)
          refusal = refusal_for(ranking, ranking_configuration_id)
          return failure([refusal]) if refusal
          if ranking.year.present?
            return failure(["ranking_configuration_id #{ranking_configuration_id} is a year ranking: set covered_year instead"])
          end
        end
        attrs["estimated_quality"] = 0 if attrs.key?("estimated_quality") && attrs["estimated_quality"].nil?

        result = nil
        # requires_new: a savepoint, so the Rollback below still undoes the writes when
        # a caller has wrapped this call in a transaction of its own.
        ::List.transaction(requires_new: true) do
          list = ::Books::List.new(attrs.merge("status" => :unapproved, "activate_after_audit" => true, "items_need_revision" => true))
          unless list.save
            result = failure(list.errors.full_messages)
            raise ActiveRecord::Rollback
          end

          ::RankedList.create!(list: list, ranking_configuration: ranking)

          started = Audits::Start.call(user: user, list: list)
          unless started.success?
            result = failure(started.errors)
            raise ActiveRecord::Rollback
          end

          result = Result.new(success?: true, data: {list: list, audit: started.data[:audit]}, errors: [])
        end
        result
      end

      def self.refusal_for(ranking, id)
        return "ranking_configuration_id #{id} is not a books ranking" unless ranking
        return "ranking_configuration_id #{id} is a member's ranking, not a global books ranking" unless ranking.global?
        "ranking_configuration_id #{id} is archived" if ranking.archived?
      end

      def self.failure(errors)
        Result.new(success?: false, data: {}, errors: errors)
      end
      private_class_method :failure
    end
  end
end
