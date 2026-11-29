# Badges and stamps shared by the per-record runs frame and the admin Workflows pages.
module WorkflowDisplayHelper
  STEP_STATE_BADGES = {
    "blocked" => "badge-ghost", "ready" => "badge-info", "running" => "badge-primary", "waiting" => "badge-warning",
    "succeeded" => "badge-success", "skipped" => "badge-ghost", "failed" => "badge-error"
  }.freeze
  RUN_STATUS_BADGES = {
    "running" => "badge-primary", "completed" => "badge-success",
    "completed_with_failures" => "badge-warning", "cancelled" => "badge-ghost"
  }.freeze

  def workflow_step_badge(state)
    tag.span(state, class: "badge badge-sm #{STEP_STATE_BADGES[state]}")
  end

  def workflow_run_badge(status)
    tag.span(status.humanize, class: "badge badge-sm #{RUN_STATUS_BADGES[status]}")
  end

  def workflow_stamp(time)
    time ? time.strftime("%Y-%m-%d %H:%M") : "–"
  end

  # The target record's name linked to its admin page, or "Type #id (removed)".
  def workflow_target_link(type, id, targets)
    target = targets[[type, id]]
    path = Admin::DomainRouting.path_for(target)
    return "#{type} ##{id} (removed)" unless path
    link_to (target.try(:name) || target.try(:title) || "#{type.demodulize} ##{id}"), path, class: "link link-primary", data: {turbo_frame: "_top"}
  end
end
