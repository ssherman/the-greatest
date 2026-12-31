# frozen_string_literal: true

module Api
  # What the member's-own-rankings endpoints share: whose rankings they are,
  # how the policy answers, and the strict parsers for the request bodies. A
  # parser that refuses has already rendered the problem and returns nil, so
  # callers follow it with `or return`.
  #
  # Every model reference is root-anchored (::Books::…, ::RankingConfiguration…):
  # inside Api::V1 a bare Books:: resolves to Api::V1::Books:: and raises NameError.
  module Rankings
    extend ActiveSupport::Concern
    include ::Api::JsonBody

    PENALTY_KEYS = %w[enabled value].freeze

    # What each setting accepts. The boolean column is NOT NULL, so null is not
    # a value for it; the two date-penalty limits, voter_count_full_credit and
    # typical_list_length are nullable integers. voter_count_curve_exponent's column is NOT NULL, so
    # null is not a value for it either.
    SETTING_TYPES = {
      "exponent" => ->(v) { v.is_a?(Numeric) },
      "bonus_pool_percentage" => ->(v) { v.is_a?(Numeric) },
      "min_list_weight" => ->(v) { v.is_a?(Integer) },
      "apply_list_dates_penalty" => ->(v) { v == true || v == false },
      "max_list_dates_penalty_age" => ->(v) { v.nil? || v.is_a?(Integer) },
      "max_list_dates_penalty_percentage" => ->(v) { v.nil? || v.is_a?(Integer) },
      "voter_count_full_credit" => ->(v) { v.nil? || v.is_a?(Integer) },
      "voter_count_curve_exponent" => ->(v) { v.is_a?(Numeric) },
      "typical_list_length" => ->(v) { v.nil? || v.is_a?(Integer) }
    }.freeze
    SETTING_DESCRIPTIONS = {
      "exponent" => "a number", "bonus_pool_percentage" => "a number", "min_list_weight" => "an integer",
      "apply_list_dates_penalty" => "true or false",
      "max_list_dates_penalty_age" => "an integer or null", "max_list_dates_penalty_percentage" => "an integer or null",
      "voter_count_full_credit" => "an integer or null", "voter_count_curve_exponent" => "a number",
      "typical_list_length" => "an integer or null"
    }.freeze

    # The reads here ask only for books:read, which an app guest holds.
    included do
      before_action :require_reader!
    end

    private

    def ranking_user = current_principal.user

    # The registry entry for this host's domain; this API serves the one kind
    # the domain has today.
    def ranking_entry = ::RankingConfigurations::Registry.for_domain(Current.domain).first

    # The caller's own configuration of this domain, or a 404 (an id that is
    # someone else's, another site's or missing is the same answer).
    def find_my_ranking!(id)
      config = ranking_user.ranking_configurations.where(type: ranking_entry.ranking_configuration_class).find_by(id: id)
      render_problem(::Api::Problem.new(:not_found, detail: "No ranking at that address")) if config.nil?
      config
    end

    # True when the policy allows `query` (e.g. :update?); otherwise renders the
    # members-only 403 and returns false. A refusal here is the membership rule:
    # a non-owner never gets this far.
    def authorize_ranking!(record, query)
      return true if ::RankingConfigurationPolicy.new(ranking_user, record).public_send(query)

      render_problem(::Api::Problem.new(:membership_required, detail: refusal_detail(record)))
      false
    end

    # Creating has no ranking to keep tuning, so it gets its own wording.
    def refusal_detail(record)
      (record == ::RankingConfiguration) ? ::My::RankingConfigurationsController::MEMBERS_ONLY_CREATE_ALERT : ::My::RankingConfigurationsController::MEMBERS_ONLY_ALERT
    end

    def refuse_ranking(detail)
      render_problem(::Api::Problem.new(:unprocessable, detail: detail))
    end

    # A string of up to `max` characters without a NUL (1 or more unless
    # `required: false`; null too when allow_nil). Else a 400 and nil.
    def ranking_text!(raw, field, max:, allow_nil: false, required: true)
      return raw if raw.nil? && allow_nil

      # The NUL check is on the raw value: String#strip would drop a trailing one.
      text = (raw.is_a?(String) && !raw.include?("\u0000")) ? raw.strip : nil
      if text.nil? || text.length > max || (required && text.empty?)
        bad_body("#{field} must be a string of #{required ? "1" : "0"} to #{max} characters#{" (or null)" if allow_nil}")
        return nil
      end

      text
    end

    # Only a JSON boolean: "yes" and "true" are rejected, not cast. A false
    # answer is a legitimate value, so callers check `performed?`.
    def ranking_flag!(raw, field)
      return raw if raw == true || raw == false

      bad_body("#{field} must be true or false")
      nil
    end

    # The `settings` object ({} when absent). Unknown keys are a 422.
    def ranking_settings!(raw)
      return {} if raw.nil?

      unless raw.is_a?(Hash)
        bad_body("settings must be an object")
        return nil
      end

      unknown = raw.keys - ::RankingConfiguration::RANKING_SETTINGS
      if unknown.any?
        refuse_ranking("Unknown setting#{"s" if unknown.size > 1}: #{unknown.join(", ")}. Settings: #{::RankingConfiguration::RANKING_SETTINGS.join(", ")}.")
        return nil
      end
      bad = raw.find { |key, value| !SETTING_TYPES.fetch(key).call(value) }
      if bad
        bad_body("settings.#{bad.first} must be #{SETTING_DESCRIPTIONS.fetch(bad.first)}")
        return nil
      end

      raw
    end

    # The penalty changes as {"<id>" => {"enabled"? => bool, "value"? => 0..100}},
    # checked whole before anything is merged or written: shape (400), then ids
    # outside the catalogue (422, all named).
    def penalty_changes!(raw, entry)
      return {} if raw.nil?

      unless raw.is_a?(Hash)
        bad_body("penalties must be an object keyed by penalty id")
        return nil
      end

      raw.each do |id, change|
        valid = id.match?(/\A[1-9]\d*\z/) && change.is_a?(Hash) && change.any? && (change.keys - PENALTY_KEYS).empty? &&
          (!change.key?("enabled") || change["enabled"] == true || change["enabled"] == false) &&
          (!change.key?("value") || (change["value"].is_a?(Integer) && change["value"].between?(0, 100)))
        next if valid

        bad_body("penalties[#{id}] must be an object with enabled (true or false) and/or value (an integer from 0 to 100)")
        return nil
      end

      asked = raw.keys.map(&:to_i)
      unknown = asked - ::RankingConfigurations::Registry.penalties_for(entry).where(id: asked).pluck(:id)
      if unknown.any?
        refuse_ranking("Unknown penalt#{(unknown.size > 1) ? "ies" : "y"}: #{unknown.join(", ")}. List the available ones with list_penalties.")
        return nil
      end

      raw
    end

    # The complete penalty map the services take: `changes` on top of `base`
    # ({penalty id => value}). nil, with a 422, when a change would turn a
    # penalty that is off on without saying at what value.
    def merged_penalties!(base, changes)
      needy = changes.select { |id, change| change["enabled"] == true && !change.key?("value") && !base.key?(id.to_i) }.keys
      if needy.any?
        refuse_ranking("Penalty #{needy.join(", ")} is off, so enabling it needs a value (0 to 100).")
        return nil
      end

      ::Services::RankingConfigurations::PenaltyChanges.merge(base: base, changes: changes)
    end

    # {penalty id => value} the configuration applies, limited to the entry's catalogue.
    def penalty_base(config, entry)
      config.penalty_applications.where(penalty_id: ::RankingConfigurations::Registry.penalties_for(entry).select(:id))
        .pluck(:penalty_id, :value).to_h
    end

    # A unique array of positive integers, at most ranking_lists_batch_max.
    def ranking_list_ids!(raw, field)
      max = Rails.application.config.x.api.ranking_lists_batch_max
      unless raw.is_a?(Array) && raw.all? { |id| id.is_a?(Integer) && id.positive? }
        bad_body("#{field} must be an array of list ids")
        return nil
      end
      if raw.uniq.size > max
        bad_body("#{field} may hold at most #{max} list ids")
        return nil
      end

      raw.uniq
    end

    # `ids` when every one is an active list of the entry's kind; otherwise a
    # 404 naming each that is not.
    def active_lists!(ids, entry)
      known = entry.list_class.constantize.where(status: :active, id: ids).pluck(:id)
      missing = ids - known
      if missing.any?
        render_problem(::Api::Problem.new(:not_found, detail: "No active list#{"s" if missing.size > 1} with id #{missing.join(", ")}"))
        return nil
      end

      ids
    end

    # {config id => active lists feeding it}, one grouped query.
    def list_counts_for(ids, entry)
      return {} if ids.empty?

      ::RankedList.where(ranking_configuration_id: ids).joins(:list)
        .where(lists: {type: entry.list_class, status: ::List.statuses[:active]})
        .group(:ranking_configuration_id).count
    end

    # The full resource: every penalty with its state, and the refreshes left.
    def ranking_json(config)
      entry = ranking_entry
      applied = config.penalty_applications.pluck(:penalty_id, :value).to_h
      penalties = ::RankingConfigurations::Registry.penalties_for(entry).order(:name, :id).map do |penalty|
        {id: penalty.id, name: penalty.name, category: penalty.category, enabled: applied.key?(penalty.id), value: applied[penalty.id]}
      end

      ::Api::V1::Books::MyRankingConfigurationResource.new(config, with_traits: :full, params: {
        entry: entry,
        list_count: list_counts_for([config.id], entry).fetch(config.id, 0),
        penalties: penalties,
        refreshes_remaining: ::RankingConfigurations::RefreshCap.remaining(ranking_user)
      }).to_h
    end
  end
end
