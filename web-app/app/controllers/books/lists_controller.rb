class Books::ListsController < PublicListsController
  ads_eligible only: [:index, :show, :users_favorites, :year_end]

  layout "books/application"

  def self.ranking_configuration_class
    Books::RankingConfiguration
  end

  def self.lists_query_class
    Books::ListsQuery
  end

  def show
    @list = Books::List.where(status: :active).find_by!(id: params[:id])
    @ranked_list = @ranking_configuration.ranked_lists.find_by(list: @list)
    # A year list sits on its public year ranking, never the main one; its page
    # is as indexable as a main-ranking list's.
    @ranked_list ||= year_ranked_list
    @year_ranking = @ranked_list.ranking_configuration if @ranked_list&.ranking_configuration&.year_ranking?
    @indexable = @ranked_list.present?

    @pagy, @list_items = pagy_path(
      @list.list_items
        .includes(listable: [:buy_links, {book_authors: :author}, {primary_image: {file_attachment: :blob}}])
        .order(Arel.sql("list_items.position ASC NULLS LAST, list_items.id ASC")),
      limit: 100
    )
  end

  # The lists on the public year rankings, newest year first (see the explainer
  # in the view). Cached and paginated like the main index.
  def year_end
    @query = params[:q].is_a?(String) ? params[:q].presence : nil

    @pagy, @ranked_lists = pagy_path(::Books::YearListsQuery.call(query: @query), limit: 50)
    @indexable = @query.blank? && @ranked_lists.any?
    @item_counts = ::ListItem.where(list_id: @ranked_lists.map(&:list_id)).group(:list_id).count
  end

  # 302, not 301: the id is per-database, and a browser holds a 301 forever.
  def users_favorites
    redirect_to books_list_path(users_favorites_list_id)
  end

  def legacy_users_favorites
    redirect_to books_list_path(users_favorites_list_id), status: :moved_permanently
  end

  private

  def year_ranked_list
    ::RankedList.includes(:ranking_configuration).find_by(
      list: @list,
      ranking_configuration_id: ::Books::RankingConfiguration.public_year_rankings.unscope(:order).select(:id)
    )
  end

  def users_favorites_list_id
    Books::List.generated_user_favorites.where(status: :active).pick(:id) ||
      raise(ActiveRecord::RecordNotFound)
  end
end
