# User-owned ranking configurations (spec: docs/superpowers/specs/
# 2026-09-12-user-ranking-configurations-design.md). Global routes; the
# domain comes from Current.domain via RankingConfigurations::Registry.
# Owner-only and never cached. The public view of a configuration is its
# /rc/:id page, gated by RankingConfigurationGating.
class My::RankingConfigurationsController < ApplicationController
  include Cacheable
  include DomainLayout
  include RankingConfigurationOwnerScoped

  DETAIL_KEYS = %w[name description user_shared].freeze
  MEMBERS_ONLY_ALERT = "Become a member to keep tuning this ranking."
  # For new/create, where no ranking exists yet.
  MEMBERS_ONLY_CREATE_ALERT = "Become a member to build your own rankings."

  layout :resolve_layout

  # A non-owner never reaches authorize (the owner-scoped lookup 404s
  # first), so a refusal here is always the membership rule.
  rescue_from Pundit::NotAuthorizedError do
    creating = action_name.in?(%w[new create])
    redirect_to(
      creating ? my_ranking_configurations_path : my_ranking_configuration_path(@ranking_configuration),
      alert: creating ? MEMBERS_ONLY_CREATE_ALERT : MEMBERS_ONLY_ALERT, status: :see_other
    )
  end

  before_action :prevent_caching
  before_action :require_domain_support!
  before_action :require_signed_in!, except: :index
  before_action :set_ranking_configuration, only: [:show, :edit, :update, :update_details, :destroy, :refresh, :state]
  before_action :reject_refresh_in_progress, only: :refresh

  # Manual refreshes per user per rolling day, one counter shared with the API
  # (RankingConfigurations::RefreshCap). Declared after the two
  # filters above so a click during a run is rejected before it counts, and
  # keyed by user id, since the action requires sign-in. with: is required:
  # Rails' default raises and renders an HTML error body.
  rate_limit to: ::RankingConfigurations::RefreshCap::LIMIT, within: ::RankingConfigurations::RefreshCap::WINDOW,
    by: -> { current_user.id },
    with: -> { refresh_limited },
    store: Rails.application.config.x.rate_limit_store,
    scope: ::RankingConfigurations::RefreshCap::SCOPE,
    name: ::RankingConfigurations::RefreshCap::NAME,
    only: :refresh

  def index
    types = domain_entries.map(&:ranking_configuration_class)
    @ranking_configurations = current_user ? current_user.ranking_configurations.where(type: types).order(created_at: :desc).to_a : []
    @can_tune = RankingConfigurationPolicy.new(current_user, ::RankingConfiguration).create?
    @pitch = !@can_tune && @ranking_configurations.empty?
    counts = @ranking_configurations.group_by(&:type).transform_values(&:size)
    @at_limit = types.all? { |type| counts.fetch(type, 0) >= ::RankingConfiguration::MAX_PER_USER }
  end

  def new
    if domain_entries.many? && params[:kind].blank?
      @entries = domain_entries
      return render :choose_kind
    end

    @entry = entry_for_new
    @start = start_param
    @ranking_configuration = @entry.ranking_configuration_class.constantize.new(new_defaults)
    authorize @ranking_configuration, policy_class: RankingConfigurationPolicy
    @penalty_groups = ::RankingConfigurations::PenaltyRows.call(entry: @entry, values: default_penalty_values)
    @seed_lists = true
    @official_list_count = official_list_count
  end

  def create
    @entry = entry_for_new
    @start = start_param
    authorize ::RankingConfiguration, policy_class: RankingConfigurationPolicy

    result = Services::RankingConfigurations::Create.call(
      user: current_user,
      entry: @entry,
      attributes: configuration_params,
      penalties: penalty_params(@entry),
      start: @start,
      seed_lists: params[:seed_lists] == "1"
    )

    if result.success?
      redirect_to my_ranking_configuration_path(result.data[:ranking_configuration]),
        notice: "Your ranking was created. We're calculating it now — this usually takes a few minutes.",
        status: :see_other
    else
      @ranking_configuration = result.data[:ranking_configuration]
      @penalty_groups = ::RankingConfigurations::PenaltyRows.call(entry: @entry, values: submitted_penalty_values(@entry))
      @seed_lists = params[:seed_lists] == "1"
      @official_list_count = official_list_count
      render :new, status: :unprocessable_entity
    end
  end

  def show
    @entry = current_entry
    @can_tune = RankingConfigurationPolicy.new(current_user, @ranking_configuration).update?
    @lists_count = @ranking_configuration.ranked_lists.count
    catalogue = ::RankingConfigurations::Registry.penalties_for(@entry)
    @penalties_total = catalogue.count
    # Only catalogue rows: a row for a penalty that has since become inert
    # (no active list carries it) is neither shown nor counted.
    @penalties_on = @ranking_configuration.penalty_applications.where(penalty_id: catalogue.select(:id)).count
  end

  def edit
    @entry = current_entry
    @penalty_groups = ::RankingConfigurations::PenaltyRows.call(
      entry: @entry,
      values: @ranking_configuration.penalty_applications.pluck(:penalty_id, :value).to_h
    )
  end

  def update
    @entry = current_entry
    result = Services::RankingConfigurations::Save.call(
      config: @ranking_configuration,
      entry: @entry,
      attributes: configuration_params,
      penalties: penalty_params(@entry)
    )

    if result.success?
      redirect_to my_ranking_configuration_path(@ranking_configuration), notice: "Your ranking was saved.", status: :see_other
    else
      @penalty_groups = ::RankingConfigurations::PenaltyRows.call(entry: @entry, values: submitted_penalty_values(@entry))
      render :edit, status: :unprocessable_entity
    end
  end

  # The one write a lapsed owner keeps: name, description and un-sharing. A
  # single-table update on purpose -- never Save, whose penalty sync would
  # delete every penalty when handed {}. Anything beyond the three details
  # refuses the whole request.
  def update_details
    raw = params[:ranking_configuration]
    extra_keys = raw.respond_to?(:keys) ? raw.keys.map(&:to_s) - DETAIL_KEYS : []
    if !raw.respond_to?(:keys) || extra_keys.any? || params.key?(:penalties)
      head :unprocessable_entity
    elsif @ranking_configuration.update(raw.permit(*DETAIL_KEYS))
      redirect_to my_ranking_configuration_path(@ranking_configuration), notice: "Your ranking was saved.", status: :see_other
    else
      redirect_to my_ranking_configuration_path(@ranking_configuration),
        alert: @ranking_configuration.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def destroy
    @ranking_configuration.destroy
    redirect_to my_ranking_configurations_path, notice: "Your ranking was deleted.", status: :see_other
  end

  def refresh
    result = Services::RankingConfigurations::RequestRefresh.call(config: @ranking_configuration)

    if result.success?
      redirect_to my_ranking_configuration_path(@ranking_configuration),
        notice: "Refresh started. This usually takes a few minutes.", status: :see_other
    elsif result.data[:reason] == :already_running
      refresh_already_running
    else
      redirect_to my_ranking_configuration_path(@ranking_configuration),
        alert: result.errors.to_sentence, status: :see_other
    end
  end

  def state
    render json: {
      refresh_status: @ranking_configuration.refresh_status,
      needs_refresh: @ranking_configuration.needs_refresh?,
      last_refreshed_at: @ranking_configuration.last_refreshed_at&.iso8601,
      last_refresh_error: @ranking_configuration.last_refresh_error,
      # The poller reads this so a run that goes stale while the page is open
      # is surfaced (reload → stalled copy + enabled button) instead of
      # polling forever on a status that never leaves "running".
      claimable: @ranking_configuration.refresh_claimable?
    }
  end

  private

  def reject_refresh_in_progress
    refresh_already_running unless @ranking_configuration.refresh_claimable?
  end

  def refresh_already_running
    redirect_to my_ranking_configuration_path(@ranking_configuration),
      alert: "A refresh is already running for this ranking.", status: :see_other
  end

  def refresh_limited
    redirect_to my_ranking_configuration_path(@ranking_configuration),
      alert: "You've used all #{::RankingConfigurations::RefreshCap::LIMIT} refreshes for today. Try again later.", status: :see_other
  end

  def entry_for_new
    return domain_entries.first if domain_entries.one?

    ::RankingConfigurations::Registry.find(Current.domain, params[:kind]) || raise(ActiveRecord::RecordNotFound)
  end

  def start_param
    (params[:start] == "scratch") ? :scratch : :official
  end

  def official_configuration
    return @official_configuration if defined?(@official_configuration)

    @official_configuration = @entry.ranking_configuration_class.constantize.default_primary
  end

  def official_list_count
    official_configuration&.ranked_lists&.count.to_i
  end

  # The new form starts from the official configuration unless the visitor
  # chose to start from scratch (model defaults).
  def new_defaults
    return {} if @start == :scratch || official_configuration.nil?

    official_configuration.slice(*::RankingConfiguration::RANKING_SETTINGS)
      .merge("min_list_weight" => official_configuration.weight_floor)
  end

  def default_penalty_values
    return {} if @start == :scratch || official_configuration.nil?

    official_configuration.penalty_applications.pluck(:penalty_id, :value).to_h
  end

  def configuration_params
    params.require(:ranking_configuration).permit(:name, :description, :user_shared, *::RankingConfiguration::RANKING_SETTINGS)
  end

  # Only the catalogue's ids are permitted, each with enabled + value. A
  # hand-built request can send penalties as a scalar; that is an empty set,
  # not a 500.
  def penalty_params(entry)
    raw = params[:penalties]
    return {} unless raw.is_a?(ActionController::Parameters)

    allowed = ::RankingConfigurations::Registry.penalties_for(entry).pluck(:id)
      .index_with { [:enabled, :value] }.transform_keys(&:to_s)
    raw.permit(allowed).to_h
  end

  def submitted_penalty_values(entry)
    penalty_params(entry).each_with_object({}) do |(id, row), values|
      values[id.to_i] = row["value"].to_i if ActiveModel::Type::Boolean.new.cast(row["enabled"])
    end
  end
end
