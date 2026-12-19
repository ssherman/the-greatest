class Admin::Books::ListsController < Admin::ListsBaseController
  include Admin::DomainScopedAuth

  helper_method :unapproved_lists_prompt, :new_lists_prompt

  # An admin puts a list an agent handed to a person back in the agents' queue.
  def return_to_queue
    @list = list_class.find(params[:id])
    authorize @list, :update?, policy_class: policy_class
    ::Services::Lists::Intake::Queue.return_to_queue(@list)
    redirect_to admin_books_list_path(@list), notice: "List returned to the queue."
  end

  # Create and update save the list and place it on its covered_year's ranking
  # in one transaction (music and games lists have no covered_year).
  def create
    @list = list_class.new(list_params)
    authorize @list, policy_class: policy_class

    if save_and_place { @list.save }
      redirect_to list_path(@list), notice: "#{item_label} list created successfully."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def update
    if save_and_place { @list.update(list_params) }
      redirect_to list_path(@list), notice: "#{item_label} list updated successfully."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  AUDIT_FILTERS = %w[not_audited verified unverifiable in_progress].freeze

  private

  def policy_class = ::Books::ListPolicy

  def permitted_params = super + [:covered_year]

  def extra_form_fields = [:covered_year]

  # Runs the block (a save), then places the list when covered_year changed. A
  # failed save or placement rolls both back and leaves the errors on @list.
  def save_and_place
    previous_year = @list.covered_year_was
    saved = false
    ::List.transaction do
      saved = yield
      raise ActiveRecord::Rollback unless saved

      if @list.saved_change_to_covered_year?
        placed = ::Services::Lists::PlaceByYear.call(list: @list, previous_year: previous_year)
        unless placed.success?
          placed.errors.each { |message| @list.errors.add(:covered_year, message) }
          saved = false
          raise ActiveRecord::Rollback
        end
      end
    end
    saved
  end

  def item_label = "Book"

  protected

  def list_class = ::Books::List

  def lists_path = admin_books_lists_path

  def list_path(list) = admin_books_list_path(list)

  def new_list_path = new_admin_books_list_path

  def edit_list_path(list) = edit_admin_books_list_path(list)

  def param_key = :books_list

  def list_audits? = true

  def audit_filter
    params[:audit].presence_in(AUDIT_FILTERS)
  end

  def items_need_revision_filter = params[:items_need_revision] == "1"

  def needs_human_filter = params[:needs_human] == "1"

  def unapproved_lists_prompt = ::Services::AgentPrompts.for_unapproved_lists

  def new_lists_prompt
    ::Services::AgentPrompts.for_new_lists(ranking_configuration: ::Books::RankingConfiguration.default_primary)
  end

  def apply_extra_filters(scope)
    scope = scope.needing_a_person if needs_human_filter
    scope = scope.where(items_need_revision: true) if items_need_revision_filter
    case audit_filter
    when "not_audited" then scope.where.not(id: ::ListAudit.done.select(:list_id))
    when "verified" then scope.where(id: ::ListAudit.latest_done.verified.select(:list_id))
    when "unverifiable" then scope.where(id: ::ListAudit.latest_done.unverifiable.select(:list_id))
    when "in_progress" then scope.where(id: ::ListAudit.open.select(:list_id))
    else scope
    end
  end

  def items_count_name = "books_count"

  def listable_includes = [:authors]

  # A generated list has no wizard: its generator writes its items.
  def wizard_path(list) = list.auto_generated? ? nil : admin_books_list_wizard_path(list_id: list.id)
end
