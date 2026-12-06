# The fact check queue's Changes page: every field the check wrote or held, and
# Revert on a written one (see Services::Books::FactCheck::Revert).
class Admin::Books::FactCheckChangesController < Admin::BaseController
  include Admin::DomainScopedAuth
  include Admin::QueuePageHelpers

  PER_PAGE = 50

  before_action :require_domain_write!, only: [:revert]

  helper_method :queue_path, :changes_path, :queue_row_path

  def index
    @type = type
    @filter = filter
    @counts = status_counts(@type)
    @pagy, rows = pagy(::Services::Books::FactCheck::Changes.scope(@filter).includes(:enrichable), limit: PER_PAGE)
    @lines = rows.flat_map { |row| ::Services::Books::FactCheck::Changes.lines(row, @filter) }
    @users = ::User.where(id: @lines.filter_map(&:reverted_by_id)).index_by(&:id)
    # The queue row each answer came from, loaded once for the page.
    request_ids = rows.filter_map { |row| row.facts.dig("queue_request_id", "value") }
    @requests = ::EnrichmentRequest.where(id: request_ids).index_by(&:id)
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

  # Same signatures as the queue controller's helpers, for the shared status tabs.
  def queue_path(type, params = {})
    admin_books_enrichment_queue_path(type.slug, params.compact)
  end

  def changes_path(_type)
    admin_books_fact_check_changes_path
  end

  # The queue row an answer came from: the queue page, showing just that row.
  def queue_row_path(line)
    request = @requests[line.enrichment.facts.dig("queue_request_id", "value")]
    return unless request

    admin_books_enrichment_queue_path(@type.slug, request: request.id)
  end
end
