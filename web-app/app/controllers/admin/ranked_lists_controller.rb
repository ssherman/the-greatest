class Admin::RankedListsController < Admin::BaseController
  include Admin::DomainScopedAuth

  before_action :set_ranking_configuration, only: [:index, :create]
  before_action :set_ranked_list, only: [:show, :destroy]
  before_action :set_list, only: [:for_list]
  before_action :require_domain_write!, only: [:create, :destroy]

  def index
    @ranked_lists = @ranking_configuration.ranked_lists
      .includes(list: :submitted_by)
      .order(weight: :desc)

    @pagy, @ranked_lists = pagy(@ranked_lists, limit: 25)

    render layout: false
  end

  # The Rankings card on the admin list page, lazy-loaded into its frame.
  def for_list
    render Admin::Lists::RankingsComponent.new(list: @list), layout: false
  end

  def show
    @ranked_list = RankedList.includes(:ranking_configuration, list: :submitted_by).find(params[:id])
  end

  def create
    @ranked_list = @ranking_configuration.ranked_lists.build(ranked_list_params)

    if @ranked_list.save
      @ranking_configuration.reload
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.replace(
              "flash",
              partial: "admin/shared/flash",
              locals: {flash: {notice: "List added successfully."}}
            ),
            turbo_stream.replace(
              "ranked_lists_list",
              template: "admin/ranked_lists/index",
              locals: {ranking_configuration: @ranking_configuration, ranked_lists: @ranking_configuration.ranked_lists.includes(list: :submitted_by).order(weight: :desc)}
            ),
            turbo_stream.replace(
              "add_list_to_configuration_modal",
              Admin::AddListToConfigurationModalComponent.new(ranking_configuration: @ranking_configuration)
            )
          ]
        end
        format.html do
          redirect_to redirect_path, notice: "List added successfully."
        end
      end
    else
      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {error: @ranked_list.errors.full_messages.join(", ")}}
          ), status: :unprocessable_entity
        end
        format.html do
          redirect_to redirect_path, alert: @ranked_list.errors.full_messages.join(", ")
        end
      end
    end
  end

  def destroy
    @ranking_configuration = @ranked_list.ranking_configuration
    list = @ranked_list.list
    @ranked_list.destroy!
    return destroy_from_list_page(list) if params[:return_to] == "list"

    @ranking_configuration.reload

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {notice: "List removed successfully."}}
          ),
          turbo_stream.replace(
            "ranked_lists_list",
            template: "admin/ranked_lists/index",
            locals: {ranking_configuration: @ranking_configuration, ranked_lists: @ranking_configuration.ranked_lists.includes(list: :submitted_by).order(weight: :desc)}
          ),
          turbo_stream.replace(
            "add_list_to_configuration_modal",
            Admin::AddListToConfigurationModalComponent.new(ranking_configuration: @ranking_configuration)
          )
        ]
      end
      format.html do
        redirect_to redirect_path, notice: "List removed successfully."
      end
    end
  end

  private

  # Removing from the admin list page redraws that page's Rankings card rather
  # than the ranking configuration page's table.
  def destroy_from_list_page(list)
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.replace(
            "flash",
            partial: "admin/shared/flash",
            locals: {flash: {notice: "List removed successfully."}}
          ),
          turbo_stream.replace(
            Admin::Lists::RankingsComponent::FRAME_ID,
            Admin::Lists::RankingsComponent.new(list: list)
          )
        ]
      end
      format.html do
        redirect_to Admin::DomainRouting.list_config(list)&.dig(:path) || music_root_path,
          notice: "List removed successfully."
      end
    end
  end

  # The list-scoped load authorizes against the list's domain; everything else
  # against the ranking configuration's. Keyed on the action, not on whether a
  # list_id is present: any request can carry a list_id, and honouring it on
  # create/destroy/index would let a user choose the domain they are checked in.
  def domain_for_auth
    if action_name == "for_list"
      list = List.find_by(id: params[:list_id])
      return list && Admin::DomainRouting.domain_for(list)&.to_s
    end

    domain_with_ranking_configuration_admin_for(RankingConfiguration.find_by(id: ranking_configuration_id_for_auth))
  end

  def access_denied_message(_domain)
    "Access denied."
  end

  def ranking_configuration_id_for_auth
    params[:ranking_configuration_id] || RankedList.find_by(id: params[:id])&.ranking_configuration_id
  end

  def set_ranking_configuration
    @ranking_configuration = RankingConfiguration.find(params[:ranking_configuration_id])
  end

  def set_list
    @list = List.find(params[:list_id])
  end

  def set_ranked_list
    @ranked_list = RankedList.find(params[:id])
  end

  def ranked_list_params
    params.require(:ranked_list).permit(:list_id)
  end

  def redirect_path
    Admin::DomainRouting.ranking_configuration_config(@ranking_configuration)&.dig(:path) || music_root_path
  end
end
