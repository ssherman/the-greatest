# The books admin's view of the workflow coordinator: how much is queued, what is
# running, what needs a person, and every run with its steps. Read-only. Every
# query is scoped to books runs, so a workflow for another domain never shows here.
class Admin::Books::WorkflowsController < Admin::Books::BaseController
  PER_PAGE = 50
  ATTENTION_LIMIT = 25
  BOOKS_TYPE_PATTERN = "Books::%"

  def index
    @summary = summary_by_workflow
    @workflows = @summary.keys.sort
    @initiators = books_runs.distinct.order(:initiated_by).pluck(:initiated_by)
    load_running_now
    load_attention

    @pagy, @runs = pagy(filtered_runs.order(created_at: :desc, id: :desc), limit: PER_PAGE)
    @runs = @runs.includes(:steps)
    @targets = Workflows::RunDisplayData.targets_for(@runs)
  end

  def show
    @run = books_runs.includes(steps: {dependencies: {prerequisite_step: :run}}).find(params[:id])
    @ledger_by_step = Workflows::RunDisplayData.ledger_rows_by_step([@run])
    @targets = Workflows::RunDisplayData.targets_for([@run]).merge(Workflows::RunDisplayData.prerequisite_targets([@run]))
    @parent_run = books_runs.find_by(id: @run.parent_run_id) if @run.parent_run_id
  end

  private

  def books_runs
    WorkflowRun.where("workflow_runs.enrichable_type LIKE ?", BOOKS_TYPE_PATTERN)
  end

  # {workflow => {status => count}} in one grouped query.
  def summary_by_workflow
    books_runs.group(:workflow, :status).count.each_with_object(Hash.new { |h, k| h[k] = {} }) do |((workflow, status), count), summary|
      summary[workflow][status.to_s] = count
    end
  end

  # Step counts for running runs, by workflow and state, with waiting split into
  # due (should be picked up now) and scheduled (a later run_after). The latest
  # scheduled run_after per workflow is the backfill's rough end.
  def load_running_now
    steps = WorkflowStep.joins(:run).merge(books_runs.running)
    @running_counts = Hash.new { |h, k| h[k] = Hash.new(0) }
    steps.where.not(state: WorkflowStep.states[:waiting]).group("workflow_runs.workflow", "workflow_steps.state").count.each do |(workflow, state), count|
      @running_counts[workflow][state_name(state)] = count
    end
    now = Time.current
    waiting = steps.where(state: WorkflowStep.states[:waiting])
    due_sql = WorkflowStep.sanitize_sql_array(["workflow_steps.run_after IS NULL OR workflow_steps.run_after <= ?", now])
    waiting.group("workflow_runs.workflow", Arel.sql(due_sql)).count.each do |(workflow, due), count|
      @running_counts[workflow][due ? "due" : "scheduled"] = count
    end
    @last_due_at = waiting.where("workflow_steps.run_after > ?", now).group("workflow_runs.workflow").maximum("workflow_steps.run_after")
    @running_workflows = @running_counts.keys.sort
  end

  def state_name(state)
    state.is_a?(Integer) ? WorkflowStep.states.key(state) : state.to_s
  end

  def load_attention
    stuck = Workflows::Stuck.new(scope: WorkflowStep.where(workflow_run_id: books_runs.select(:id)), limit: ATTENTION_LIMIT)
    @attention_count = stuck.count
    @attention_rows = stuck.call
  end

  # A filter applies only when its param is a plain string (a hash-valued param
  # is ignored) and, for workflow, names a known workflow.
  def filtered_runs
    scope = books_runs
    scope = scope.where(workflow: params[:workflow]) if string_param(:workflow) && @workflows.include?(params[:workflow])
    scope = scope.where(status: params[:status]) if WorkflowRun.statuses.key?(string_param(:status))
    scope = scope.where(initiated_by: params[:initiated_by]) if string_param(:initiated_by).present?
    if WorkflowStep.states.key?(string_param(:step_state))
      scope = scope.where("EXISTS (SELECT 1 FROM workflow_steps s WHERE s.workflow_run_id = workflow_runs.id AND s.state = ?)",
        WorkflowStep.states[params[:step_state]])
    end
    scope
  end

  def string_param(key)
    params[key] if params[key].is_a?(String)
  end
end
