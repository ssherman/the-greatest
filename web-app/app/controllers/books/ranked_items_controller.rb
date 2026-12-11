class Books::RankedItemsController < RankedItemsController
  include Pagy::Method
  include Cacheable
  include PathBasedPagination
  include CsvExportable

  layout "books/application"

  ads_eligible only: :index

  before_action :find_ranking_configuration
  before_action :validate_ranking_configuration_type, if: -> { @ranking_configuration.present? }
  before_action :find_collection
  before_action :cache_for_index_page, only: [:index]

  def self.ranking_configuration_class
    Books::RankingConfiguration
  end

  def index
    filters = Books::FilterParams.call(params)

    # A merged or renamed category slug: send the visitor (and search engines)
    # to the canonical URL, keeping every other segment.
    if filters.redirect?
      return redirect_to(Books::FilterPath.call(
        categories: filters.categories,
        countries: @collection ? [] : filters.countries,
        year_start: filters.year_start,
        year_end: filters.year_end,
        page: params[:page],
        ranking_configuration: @ranking_configuration,
        collection: @collection
      ), status: :moved_permanently)
    end

    @categories = filters.categories
    # Country filtering has no place in the collection URL grammar (see
    # collection_bases in routes.rb -- there is no "written-by" base under a
    # collection), so a ?country_id= query string must not silently apply on
    # a collection page: it would compose a canonical the app can't route to,
    # and that canonical would get indexed (mirrors the fix at 6d75c0ad for
    # ?collection= leaking into the homepage).
    @countries = @collection ? [] : filters.countries
    @year_start = filters.year_start
    @year_end = filters.year_end
    @filtered = @categories.any? || @countries.any? || @year_start.present? || @year_end.present?

    @show_hero = !@filtered && params[:page].blank? && params[:ranking_configuration_id].blank? && @collection.nil?

    @page_title = Books::FilterTitle.call(
      categories: @categories,
      countries: @countries,
      year_start: @year_start,
      year_end: @year_end,
      collection: @collection
    )
    # An /rc/ URL is noindex per the books public-UI spec's D4, so it gets no
    # canonical at all: emitting one that carries /rc/ would break D4, and one
    # pointing away would pair noindex with a canonical whose noindex can
    # propagate to the real page.
    if params[:ranking_configuration_id].blank?
      @canonical_path = Books::FilterPath.call(
        categories: @categories,
        countries: @countries,
        year_start: @year_start,
        year_end: @year_end,
        page: params[:page],
        collection: @collection
      )
    end

    @pagy, @ranked_books = pagy_path(
      Books::RankedBooksQuery.call(
        ranking_configuration: @ranking_configuration,
        categories: @categories,
        countries: @countries,
        year_start: @year_start,
        year_end: @year_end,
        collection: @collection
      ),
      limit: 100
    )

    @indexable = Books::FilterPath.indexable?(categories: @categories, countries: @countries) &&
      (!@filtered || @ranked_books.any?)
    @csv_export_path = csv_export_path
  end

  # GET (/rc/:ranking_configuration_id)/export.csv
  #
  # Filters arrive as query params and are parsed by the same FilterParams the
  # page uses, so the relation is identical by construction. `collection` is a
  # query param here, unlike index (see find_collection): this endpoint is
  # uncached, nofollow and sign-in only, so the soft-duplicate-URL concern
  # that keeps ?collection= off the index does not apply.
  def export
    filters = Books::FilterParams.call(params)
    collection = export_collection
    unfiltered = filters.categories.empty? && filters.countries.empty? &&
      filters.year_start.blank? && filters.year_end.blank? && collection.nil?

    return serve_prebuilt_or_prepare(@ranking_configuration) if unfiltered && current_user.member?

    relation = Books::RankedBooksQuery.call(
      ranking_configuration: @ranking_configuration,
      categories: filters.categories,
      countries: filters.countries,
      year_start: filters.year_start,
      year_end: filters.year_end,
      collection: collection
    )
    send_on_demand_ranked_items(relation, row_class: CsvExports::Books::RankedBookRow,
      filename: CsvExports::Registry.filename_for(@ranking_configuration))
  end

  private

  def export_collection
    slug = params[:collection]
    return nil if slug.blank?

    Collections::Registry.find(:books, slug) || raise(ActiveRecord::RecordNotFound)
  end

  # The export link for the page being rendered: the same filters, as query
  # params, on the export route that matches the configuration in the URL.
  def csv_export_path
    filter_params = {
      category_id: @categories.map(&:slug).join(",").presence,
      country_id: @countries.map(&:slug).join(",").presence,
      published_start: @year_start.presence,
      published_end: @year_end.presence,
      collection: @collection&.slug
    }.compact

    if params[:ranking_configuration_id].present?
      books_rc_export_path(ranking_configuration_id: @ranking_configuration.id, format: :csv, **filter_params)
    else
      books_export_path(format: :csv, **filter_params)
    end
  end

  # The preparing page's way back: the rankings page for the configuration
  # in the URL (CsvExportable#csv_export_back_path).
  def csv_export_back_path
    if params[:ranking_configuration_id].present?
      books_rc_path(ranking_configuration_id: @ranking_configuration.id)
    else
      books_root_path
    end
  end

  # request.path_parameters, not params: params also picks up the query
  # string, and on a non-collection route (e.g. plain "/") there is no
  # :collection path segment, so params[:collection] would fall through to
  # ?collection=africa and let a query string reach the exact soft-duplicate
  # URL space the route's Regexp.union constraint exists to prevent.
  # path_parameters only contains what a route that passed the regex
  # populated.
  #
  # The route regex already restricts :collection to known slugs; this is the
  # defensive half, and the only thing standing between a future loosened
  # constraint and a 500.
  def find_collection
    slug = request.path_parameters[:collection]
    return if slug.blank?

    @collection = Collections::Registry.find(:books, slug)
    raise ActiveRecord::RecordNotFound if @collection.nil?
  end
end
