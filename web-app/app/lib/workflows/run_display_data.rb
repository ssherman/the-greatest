# The two lookups every workflow-run page needs beyond the runs themselves, so the
# per-record frame and the admin Workflows pages load them the same way: each
# step's ledger rows, and the records runs point at, one query per type.
module Workflows
  module RunDisplayData
    module_function

    # One query for every step's ledger rows, grouped by step id. Takes runs
    # whose steps are already loaded.
    def ledger_rows_by_step(runs)
      step_ids = runs.flat_map { |run| run.steps.map(&:id) }
      Enrichment.where(workflow_step_id: step_ids).order(:created_at, :id).group_by(&:workflow_step_id)
    end

    # The record each unsatisfied prerequisite's run belongs to, so the view can
    # link to it without a query per edge.
    def prerequisite_targets(runs)
      prerequisite_runs = runs.flat_map(&:steps).flat_map(&:dependencies)
        .reject(&:satisfied_at).map { |edge| edge.prerequisite_step.run }.uniq
      targets_for(prerequisite_runs)
    end

    # {[enrichable_type, enrichable_id] => record} for the given runs, one query
    # per type. A deleted record, or a type that no longer exists, is absent.
    def targets_for(runs)
      runs.group_by(&:enrichable_type).flat_map do |type, group|
        klass = type.safe_constantize
        next [] unless klass
        klass.where(id: group.map(&:enrichable_id).uniq).map { |record| [[type, record.id], record] }
      end.to_h
    end
  end
end
