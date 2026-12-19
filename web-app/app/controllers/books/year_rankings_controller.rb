# The public pages for year rankings ("The Best Books of 2025"). These are the
# canonical URLs for a year ranking. /rc/:id still serves a public year ranking
# (noindex), so these are the indexable way in. A year with no active list or no
# ranked book is not public and 404s here.
class Books::YearRankingsController < ApplicationController
  ads_eligible only: [:index, :show, :lists]

  include Pagy::Method
  include Cacheable
  include PathBasedPagination

  layout "books/application"

  SHOWN_LISTS = 10

  before_action :cache_for_index_page, only: [:index]
  before_action :cache_for_show_page, only: [:show, :lists]

  def index
    @year_rankings = ::Books::RankingConfiguration.public_year_rankings.to_a
    @counts = ::Books::RankingConfigurationCounts.call(@year_rankings.map(&:id))
    @canonical_path = books_year_rankings_path
    @indexable = @year_rankings.any?
  end

  def show
    @year_ranking = ::Books::RankingConfiguration.public_year_rankings.find_by!(year: params[:year])
    @year = @year_ranking.year
    @list_count = ::Books::RankingConfigurationCounts.call([@year_ranking.id]).dig(@year_ranking.id, :list_count)
    @ranked_lists = ranked_lists_for(@year_ranking).limit(SHOWN_LISTS)
    @more_lists = @list_count > SHOWN_LISTS
    @canonical_path = if params[:page].to_i > 1
      books_year_ranking_page_path(year: @year, page: params[:page].to_i)
    else
      books_year_ranking_path(year: @year)
    end
    @indexable = true

    @pagy, @ranked_books = pagy_path(
      ::Books::RankedBooksQuery.call(
        ranking_configuration: @year_ranking,
        categories: [], countries: [], year_start: nil, year_end: nil, collection: nil
      ),
      limit: 100
    )
  end

  # Every list the year ranking is built from, heaviest first. The year page
  # shows the top few and links here for the rest.
  def lists
    @year_ranking = ::Books::RankingConfiguration.public_year_rankings.find_by!(year: params[:year])
    @year = @year_ranking.year
    @canonical_path = if params[:page].to_i > 1
      books_year_ranking_lists_page_path(year: @year, page: params[:page].to_i)
    else
      books_year_ranking_lists_path(year: @year)
    end
    @indexable = true

    @pagy, @ranked_lists = pagy_path(ranked_lists_for(@year_ranking), limit: 50)
    @item_counts = ::ListItem.where(list_id: @ranked_lists.map(&:list_id)).group(:list_id).count
  end

  private

  def ranked_lists_for(year_ranking)
    year_ranking.ranked_lists.with_active_list.includes(:list)
      .order(Arel.sql("ranked_lists.weight DESC NULLS LAST, lists.id"))
  end
end
