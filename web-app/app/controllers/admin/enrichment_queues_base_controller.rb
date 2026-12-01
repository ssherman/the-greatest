# The admin page for the enrichment queues (EnrichmentRequest): per type, the
# counts, the Copy prompt an agent is started with, a Fill form, the items and a
# Re-queue button. Each domain supplies a routable subclass naming its domain and
# route prefix (see Admin::Books::EnrichmentQueuesController); the types come
# from Services::EnrichmentQueue::Registry, so a new type needs no change here.
#
# Fill only enqueues a job: the fill walks the candidates in the background, and
# the page is reloaded to see the counts move.
class Admin::EnrichmentQueuesBaseController < Admin::BaseController
  include Admin::DomainScopedAuth
  include Admin::QueuePageHelpers

  before_action :set_type, only: [:show, :fill]
  before_action :set_request, only: [:requeue, :retry_apply]
  before_action :require_domain_write!, only: [:fill, :requeue, :retry_apply]

  STATUSES = ::EnrichmentRequest.statuses.keys.freeze
  VIAS = ::EnrichmentRequest.resolved_via.keys.freeze
  PER_PAGE = 50

  helper_method :queues_path, :queue_path, :fill_path, :requeue_path, :retry_apply_path, :changes_path, :stale_submitted?, :record_name

  def index
    @types = types
    @research_via = Rails.application.config.x.ai.research_via
    kinds = @types.map(&:kind)
    grouped = ::EnrichmentRequest.where(kind: kinds).group(:kind, :status).count
    @counts = kinds.index_with do |kind|
      STATUSES.index_with { |status| grouped.fetch([kind, status], 0) }
    end
    @prompts = @types.index_with { |type| ::Services::AgentPrompts.for_enrichment(type) }
  end

  def show
    @statuses = STATUSES
    # request=<id> (the Changes page's link) shows that one row, on its own status tab.
    @only = ::EnrichmentRequest.for_kind(@type.kind).find_by(id: params[:request]) if params[:request].present?
    @status = @only&.status || (STATUSES.include?(params[:status]) ? params[:status] : "pending")
    @counts = status_counts(@type)
    @vias = VIAS
    @via = params[:via] if VIAS.include?(params[:via]) && resolved_tab?
    in_tab = ::EnrichmentRequest.for_kind(@type.kind).where(status: @status)
    @outcome_counts = in_tab.where.not(outcome: nil).group(:outcome).count
    @outcome = params[:outcome] if @outcome_counts.key?(params[:outcome])
    in_tab = in_tab.where(id: @only.id) if @only
    rows = in_tab.includes(:enrichable, :resolved_by, :claimed_by)
    rows = rows.where(resolved_via: @via) if @via
    rows = rows.where(outcome: @outcome) if @outcome
    rows = resolved_tab? ? rows.order(Arel.sql("resolved_at DESC NULLS LAST"), id: :desc) : rows.order(:priority, :id)
    @pagy, @requests = pagy(rows, limit: PER_PAGE)
  end

  def fill
    scope = params[:scope].to_s
    unless ::Services::EnrichmentQueue::Type::SCOPES.include?(scope)
      redirect_to queues_path, alert: "Unknown scope. Choose ranked or all."
      return
    end

    limit = params[:limit].to_s.strip
    unless limit.empty? || limit.match?(/\A[1-9]\d*\z/)
      redirect_to queues_path, alert: "The limit must be a positive whole number, or blank for no limit."
      return
    end

    ::EnrichmentQueue::FillJob.perform_async(@type.kind, scope, limit.empty? ? nil : limit.to_i)
    redirect_to queues_path, notice: "Fill queued for #{@type.label}. It runs in the background: reload this page in a moment to see the counts."
  end

  def requeue
    type = ::Services::EnrichmentQueue::Registry.fetch(@request.kind)
    result = ::Services::EnrichmentQueue::Requeue.call(request: @request, user: current_user)
    if result.success?
      redirect_to queue_path(type), notice: "Put back in the queue."
    else
      redirect_to queue_path(type), alert: result.errors.first[:detail]
    end
  end

  def retry_apply
    type = ::Services::EnrichmentQueue::Registry.fetch(@request.kind)
    result = ::Services::EnrichmentQueue::RetryApply.call(request: @request, user: current_user)
    back = queue_path(type, status: params[:status].presence_in(STATUSES))
    if result.success?
      redirect_to back, notice: "Apply queued again."
    else
      redirect_to back, alert: result.errors.first[:detail]
    end
  end

  private

  def domain
    raise NotImplementedError, "Subclass must implement domain"
  end

  def route_prefix
    raise NotImplementedError, "Subclass must implement route_prefix"
  end

  def types
    ::Services::EnrichmentQueue::Registry.for_domain(domain)
  end

  def set_type
    @type = ::Services::EnrichmentQueue::Registry.find(domain: domain, slug: params[:type])
    head :not_found unless @type
  end

  def set_request
    @request = ::EnrichmentRequest.where(kind: types.map(&:kind)).find(params[:id])
  end

  def resolved_tab?
    %w[done skipped failed].include?(@status)
  end

  def queues_path
    public_send(:"#{route_prefix}enrichment_queues_path")
  end

  def queue_path(type, params = {})
    public_send(:"#{route_prefix}enrichment_queue_path", type.slug, params.compact)
  end

  def fill_path(type)
    public_send(:"fill_#{route_prefix}enrichment_queue_path", type.slug)
  end

  def requeue_path(request)
    public_send(:"#{route_prefix}requeue_enrichment_request_path", request)
  end

  def retry_apply_path(request)
    public_send(:"#{route_prefix}retry_apply_enrichment_request_path", request)
  end

  # The Changes page of a type that overwrites stored values (nil for the rest).
  def changes_path(type)
    return unless type.admin_changes?

    public_send(:"#{route_prefix}#{type.slug}_changes_path")
  end

  # Offered on a submitted row whose apply job has been silent long enough that it is probably lost.
  def stale_submitted?(request)
    request.submitted? && request.resolved_at.present? && request.resolved_at < ::Services::EnrichmentQueue::RetryApply::STALE_AFTER.ago
  end

  # A deleted record leaves its row behind (the association has no foreign key).
  def record_name(record)
    return "(deleted)" unless record

    %i[title name].filter_map { |attribute| record.try(attribute).presence }.first || "##{record.id}"
  end
end
