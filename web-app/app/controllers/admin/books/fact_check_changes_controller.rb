# The fact check queue's Changes page: every field the check wrote or held, and
# Revert on a written one (see Services::Books::FactCheck::Revert).
class Admin::Books::FactCheckChangesController < Admin::BaseController
  include Admin::DomainScopedAuth

  PER_PAGE = 50

  before_action :require_domain_write!, only: [:revert]

  helper_method :queue_path, :queue_row_path, :user_name

  def index
    @type = type
    @filter = filter
    @statuses = Admin::EnrichmentQueuesBaseController::STATUSES
    grouped = ::EnrichmentRequest.for_kind(type.kind).group(:status).count
    @counts = @statuses.index_with { |status| grouped.fetch(status, 0) }
    @pagy, rows = pagy(::Services::Books::FactCheck::Changes.scope(@filter).includes(:enrichable), limit: PER_PAGE)
    @lines = rows.flat_map { |row| ::Services::Books::FactCheck::Changes.lines(row, @filter) }
    @users = ::User.where(id: @lines.filter_map(&:reverted_by_id)).index_by(&:id)
  end

  def revert
    row = ::Enrichment.where(kind: ::Services::Books::FactCheck::RecordAnswer::KIND).find(params[:id])
    result = ::Services::Books::FactCheck::Revert.call(enrichment: row, field: params[:field], user: current_user)
    back = admin_books_fact_check_changes_path(filter: filter, page: params[:page].presence)
    if result.success?
      redirect_to back, notice: "Put the old value back."
    else
      redirect_to back, alert: result.errors.first[:detail]
    end
  end

  private

  def domain = :books

  def type
    ::Services::EnrichmentQueue::Registry.find(domain: :books, slug: "fact_check")
  end

  def filter
    ::Services::Books::FactCheck::Changes::FILTERS.include?(params[:filter]) ? params[:filter] : "written"
  end

  def queue_path(**options)
    admin_books_enrichment_queue_path(type.slug, options.compact)
  end

  # The queue row an answer came from, found through the id the ledger kept.
  def queue_row_path(line)
    id = line.enrichment.facts.dig("queue_request_id", "value")
    request = ::EnrichmentRequest.find_by(id: id) if id
    return unless request

    admin_books_enrichment_queue_path(type.slug, status: request.status, anchor: "request-#{request.id}")
  end

  def user_name(user)
    return unless user

    user.display_name.presence || user.name.presence || user.email
  end
end
