class Admin::RankingConfigurationsController < Admin::BaseController
  before_action :set_ranking_configuration, only: [:show, :edit, :update, :destroy, :execute_action]
  before_action :authorize_ranking_configuration, only: [:show, :edit, :update, :destroy, :execute_action]

  helper_method :ranking_configurations_path, :ranking_configuration_path,
    :new_ranking_configuration_path, :edit_ranking_configuration_path,
    :execute_action_ranking_configuration_path,
    :index_action_ranking_configurations_path,
    :index_heading, :index_subheading, :type_label,
    :ranking_configuration_policy

  def index
    authorize ranking_configuration_class, policy_class: policy_class
    load_ranking_configurations_for_index
  end

  def show
    @ranking_configuration = ranking_configuration_class
      .includes(:primary_mapped_list, :secondary_mapped_list, penalty_applications: :penalty, ranked_lists: {list: :submitted_by})
      .find(params[:id])
    @agent_prompt = agent_prompt_for(@ranking_configuration)
  end

  def new
    @ranking_configuration = ranking_configuration_class.new
    authorize @ranking_configuration, policy_class: policy_class
  end

  def create
    @ranking_configuration = ranking_configuration_class.new(ranking_configuration_params)
    authorize @ranking_configuration, policy_class: policy_class

    if @ranking_configuration.save
      redirect_to ranking_configuration_path(@ranking_configuration), notice: "Ranking configuration created successfully."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @ranking_configuration.update(ranking_configuration_params)
      redirect_to ranking_configuration_path(@ranking_configuration), notice: "Ranking configuration updated successfully."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    @ranking_configuration.destroy!
    redirect_to ranking_configurations_path, notice: "Ranking configuration deleted successfully."
  end

  def execute_action
    validate_action_name!
    action_class = "Actions::Admin::#{params[:action_name]}".constantize
    result = action_class.call(user: current_user, models: [@ranking_configuration], fields: params.except(:controller, :action, :id, :action_name))

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace(
          "flash",
          partial: "admin/shared/flash",
          locals: {result: result}
        )
      end
      format.html { redirect_to ranking_configuration_path(@ranking_configuration), notice: result.message }
    end
  end

  def index_action
    authorize ranking_configuration_class, :index_action?, policy_class: policy_class
    validate_action_name!
    ranking_configuration_ids = params[:ranking_configuration_ids] || []

    # If no IDs provided, use all configurations of this type
    ranking_configurations = if ranking_configuration_ids.empty?
      ranking_configuration_class.all
    else
      ranking_configuration_class.where(id: ranking_configuration_ids)
    end

    action_class = "Actions::Admin::#{params[:action_name]}".constantize
    result = action_class.call(user: current_user, models: ranking_configurations)

    respond_to do |format|
      format.turbo_stream do
        load_ranking_configurations_for_index

        render turbo_stream: [
          turbo_stream.replace("flash", partial: "admin/shared/flash", locals: {result: result}),
          turbo_stream.replace("ranking_configurations_table", partial: table_partial_path, locals: {ranking_configurations: @ranking_configurations, pagy: @pagy})
        ]
      end
      format.html { redirect_to ranking_configurations_path, notice: result.message }
    end
  end

  private

  # The Copy prompt a domain's ranking page offers; nil means no button.
  def agent_prompt_for(config) = nil

  def set_ranking_configuration
    @ranking_configuration = ranking_configuration_class.find(params[:id])
  end

  def authorize_ranking_configuration
    authorize @ranking_configuration, policy_class: policy_class
  end

  def load_ranking_configurations_for_index
    # to_s first: ?q[]=x arrives as an Array, and sanitize_sql_like needs a String.
    search = params[:q].to_s.presence
    if search
      @ranking_configurations = ranking_configuration_class
        .where("name ILIKE ?", "%#{::RankingConfiguration.sanitize_sql_like(search)}%")
    else
      sort_column = sortable_column(params[:sort])

      @ranking_configurations = ranking_configuration_class.all
        .order(sort_column)
    end

    @pagy, @ranking_configurations = pagy(@ranking_configurations, limit: 25)
  end

  def sortable_column(column)
    allowed_columns = {
      "id" => "ranking_configurations.id",
      "name" => "ranking_configurations.name",
      "algorithm_version" => "ranking_configurations.algorithm_version",
      "published_at" => "ranking_configurations.published_at",
      "created_at" => "ranking_configurations.created_at"
    }

    allowed_columns.fetch(column.to_s, "ranking_configurations.name")
  end

  def ranking_configuration_params
    params.require(:ranking_configuration).permit(
      :name,
      :description,
      :global,
      :primary,
      :archived,
      :published_at,
      :algorithm_version,
      :exponent,
      :bonus_pool_percentage,
      :min_list_weight,
      :voter_count_full_credit,
      :voter_count_curve_exponent,
      :typical_list_length,
      :list_limit,
      :apply_list_dates_penalty,
      :max_list_dates_penalty_age,
      :max_list_dates_penalty_percentage,
      :year,
      :primary_mapped_list_cutoff_limit,
      :secondary_mapped_list_cutoff_limit
    )
  end

  def ranking_configuration_class
    raise NotImplementedError, "Subclass must implement ranking_configuration_class"
  end

  def ranking_configurations_path(**opts)
    raise NotImplementedError, "Subclass must implement ranking_configurations_path"
  end

  def ranking_configuration_path(config, **opts)
    raise NotImplementedError, "Subclass must implement ranking_configuration_path"
  end

  def new_ranking_configuration_path
    raise NotImplementedError, "Subclass must implement new_ranking_configuration_path"
  end

  def edit_ranking_configuration_path(config)
    raise NotImplementedError, "Subclass must implement edit_ranking_configuration_path"
  end

  def execute_action_ranking_configuration_path(config, **opts)
    raise NotImplementedError, "Subclass must implement execute_action_ranking_configuration_path"
  end

  def index_action_ranking_configurations_path(**opts)
    raise NotImplementedError, "Subclass must implement index_action_ranking_configurations_path"
  end

  # validate_action_name! is inherited from Admin::BaseController; this class only
  # declares which names it accepts.
  def allowed_action_names
    %w[RefreshRankings BulkCalculateWeights GenerateDynamicLists CreateNextYearConfiguration RegenerateCsvExport ArchiveRanking]
  end

  def table_partial_path
    "admin/ranking_configurations/table"
  end

  def index_heading
    "Ranking Configurations"
  end

  def index_subheading
    "Manage ranking configurations and algorithms"
  end

  def type_label
    ""
  end

  def policy_class
    raise NotImplementedError, "Subclass must implement policy_class"
  end

  # Helper method for views to check permissions using the correct policy class
  def ranking_configuration_policy
    policy_class.new(current_user, @ranking_configuration)
  end

  def domain_name
    raise NotImplementedError, "Subclass must implement domain_name"
  end
end
