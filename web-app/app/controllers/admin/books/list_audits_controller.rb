class Admin::Books::ListAuditsController < Admin::Books::BaseController
  before_action :require_domain_write!, only: [:release]

  PER_PAGE = 50

  def index
    @counts = ::Services::Lists::Audits::Counts.call
    @agent_prompt = ::Services::AgentPrompts.for_list_audit
    # The id tiebreak keeps the order total, so audits that share a started_at
    # neither repeat nor go missing across a page boundary.
    @pagy, @audits = pagy(books_audits.includes(:list, :user).order(started_at: :desc, id: :desc), limit: PER_PAGE)
  end

  def release
    audit = books_audits.find(params[:id])
    result = ::Services::Lists::Audits::Release.call(audit: audit, user: current_user, admin: true)

    if result.success?
      redirect_back_or_to admin_books_list_audits_path, notice: "Audit released."
    else
      redirect_back_or_to admin_books_list_audits_path, alert: result.errors.to_sentence
    end
  end

  private

  def books_audits
    ::ListAudit.joins(:list).where(lists: {type: "Books::List"})
  end
end
