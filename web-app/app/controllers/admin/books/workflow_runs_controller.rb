# The "Enrichment runs" frame on a book's or author's admin page: the newest
# runs against that record, with each step's state and what it is waiting on.
class Admin::Books::WorkflowRunsController < Admin::Books::BaseController
  before_action :set_item
  before_action :authorize_item

  RUN_LIMIT = 20

  def index
    @runs = WorkflowRun.where(enrichable: @item)
      .includes(steps: {dependencies: {prerequisite_step: :run}})
      .order(created_at: :desc, id: :desc).limit(RUN_LIMIT)
    @ledger_by_step = Workflows::RunDisplayData.ledger_rows_by_step(@runs)
    @targets = Workflows::RunDisplayData.prerequisite_targets(@runs)
    render layout: false
  end

  private

  def domain_auth_parent
    @domain_auth_parent ||= Admin::DomainRouting.parent_from_params(params, domain: current_domain)
  end

  def set_item
    @item = domain_auth_parent
    raise ActiveRecord::RecordNotFound, "No book or author given" unless @item.is_a?(::Books::Book) || @item.is_a?(::Books::Author)
  end

  # The same policy call the parent's own show page makes.
  def authorize_item
    authorize @item, :show?
  end
end
