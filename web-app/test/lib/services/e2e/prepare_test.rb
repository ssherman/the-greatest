require "test_helper"

module Services
  module E2e
    class PrepareTest < ActiveSupport::TestCase
      SYNC_OK = ::Services::Billing::SyncPlans::Result.new(success?: true, data: {resolved: %w[membership_monthly]}, errors: [])
      SYNC_FAILED = ::Services::Billing::SyncPlans::Result.new(success?: false, data: {resolved: [], failures: ["membership_monthly"], invalid: []}, errors: ["membership_monthly: no active price"])

      setup do
        @admin = User.create!(email: "e2e-admin@example.com")
        @user = User.create!(email: "e2e-user@example.com")
        @member = User.create!(email: "e2e-member@example.com")
        @bystander = User.create!(email: "bystander@example.com")
        @manifest_path = Rails.root.join("tmp", "e2e-prepare-test-#{Process.pid}", "nested", "seed.json")
        @store = ActiveSupport::Cache::MemoryStore.new
      end

      teardown do
        FileUtils.rm_rf(@manifest_path.dirname.dirname)
      end

      def emails(admin: @admin.email, user: @user.email, member: @member.email)
        {admin: admin, user: user, member: member}
      end

      def prepare(sync: stub(call: SYNC_OK), **overrides)
        Prepare.call(emails: emails,
          manifest_path: @manifest_path,
          review_target: 5,
          anchor_slug: "war-and-peace",
          required_slugs: {books: %w[war-and-peace], books_categories: %w[fiction], games_categories: []},
          scratch_book_slugs: %w[of-mice-and-men],
          sync_plans: sync,
          rate_limit_store: @store, **overrides)
      end

      test "promotes the admin, strips the user's comp, comps the member, and all three stay non-admin except the admin" do
        @user.memberships.create!(source: :comped, status: :active, current_period_end: nil, note: "stray comp")
        result = prepare
        assert result.success?, result.errors.inspect

        assert_equal "admin", @admin.reload.role
        assert_equal "user", @user.reload.role
        assert_equal "user", @member.reload.role
        assert_not @admin.member?
        assert_not @user.member?
        assert @member.member?
        assert_equal 1, @member.memberships.source_comped.count
      end

      test "is idempotent: a second run leaves exactly one comp and the same review and list counts" do
        prepare
        first = [@member.memberships.count, @user.reviews.count, ::Books::UserList.where(user: @user, name: [Prepare::PUBLIC_LIST_NAME, Prepare::PRIVATE_LIST_NAME]).count]
        prepare
        second = [@member.memberships.count, @user.reviews.count, ::Books::UserList.where(user: @user, name: [Prepare::PUBLIC_LIST_NAME, Prepare::PRIVATE_LIST_NAME]).count]
        assert_equal first, second
        assert_equal [1, 5, 2], second
      end

      test "resets the user's book reviews to the exact target, with every rating present and the anchor reviewed" do
        stray = books_books(:crime_and_punishment)
        @user.reviews.create!(reviewable: stray, rating: 2, body: "stray")

        result = prepare
        assert result.success?, result.errors.inspect

        reviews = @user.reviews.where(reviewable_type: "Books::Book")
        assert_equal 5, reviews.count
        assert_equal [1, 2, 3, 4, 5], reviews.pluck(:rating).map { |r| Review.rating_bucket(r) }.sort
        assert reviews.pluck(:rating).any? { |r| r.to_d % 1 != 0 }, "some seeded ratings are fractional"
        assert reviews.exists?(reviewable: books_books(:war_and_peace))
      end

      test "resets the user's reader profile to private and empty, leaving a bystander's alone" do
        mine = ::Books::Profile.create!(user: @user, public: true, display_name: "E2E Reader", show_stats: true, show_reviews: true)
        theirs = ::Books::Profile.create!(user: @bystander, public: true, display_name: "Bystander", show_stats: true)
        assert prepare.success?

        mine.reload
        assert_not mine.public?
        assert_nil mine.display_name
        assert_equal [], ::Books::Profile::SECTIONS.select { |section| mine.show?(section) }
        assert theirs.reload.public?
      end

      test "runs with no reader profile to reset" do
        assert prepare.success?
        assert_nil ::Books::Profile.find_by(user: @user)
      end

      test "touches no other user's reviews or lists" do
        @bystander.reviews.create!(reviewable: books_books(:war_and_peace), rating: 4)
        before = [@bystander.reviews.count, ::Books::UserList.where(user: @bystander).count]

        prepare

        assert_equal before, [@bystander.reviews.count, ::Books::UserList.where(user: @bystander).count]
      end

      test "recreates the public and private lists with items and reports their ids" do
        old = ::Books::UserList.create!(user: @user, name: Prepare::PUBLIC_LIST_NAME, list_type: :custom, public: false)

        result = prepare
        assert result.success?, result.errors.inspect

        public_list = ::Books::UserList.find(result.data[:lists][:public_books])
        private_list = ::Books::UserList.find(result.data[:lists][:private_books])
        assert_not ::Books::UserList.exists?(old.id)
        assert_equal [Prepare::PUBLIC_LIST_NAME, true, 3], [public_list.name, public_list.public, public_list.user_list_items.count]
        assert_equal [Prepare::PRIVATE_LIST_NAME, false, 1], [private_list.name, private_list.public, private_list.user_list_items.count]
        assert_equal @user, public_list.user
      end

      test "seeds one claimable unapproved books list, and puts it back on a rerun" do
        assert prepare.success?
        list = ::Books::List.find_by!(name: Prepare::UNAPPROVED_LIST_NAME)
        list.update_columns(status: ::List.statuses[:active], activate_after_audit: true)
        assert prepare.success?
        assert_equal 1, ::Books::List.where(name: Prepare::UNAPPROVED_LIST_NAME).count
        assert ::Services::Lists::Intake::Queue.claimable_by_id?(list.reload)
      end

      test "recreates the edit list with every item in position order and leaves a bystander's same-named list alone" do
        bystander_list = ::Books::UserList.create!(user: @bystander, name: Prepare::EDIT_LIST_NAME, list_type: :custom)
        bystander_list.user_list_items.create!(listable: books_books(:war_and_peace))
        old = ::Books::UserList.create!(user: @user, name: Prepare::EDIT_LIST_NAME, list_type: :custom)
        old.user_list_items.create!(listable: books_books(:war_and_peace))

        result = prepare
        assert result.success?, result.errors.inspect

        edit_list = ::Books::UserList.find(result.data[:lists][:edit_books])
        assert_not ::Books::UserList.exists?(old.id)
        assert_equal [@user, Prepare::EDIT_LIST_NAME, false], [edit_list.user, edit_list.name, edit_list.manually_ordered]
        positions = edit_list.user_list_items.order(:position).pluck(:position)
        assert_operator positions.size, :>=, 3
        assert_equal (1..positions.size).to_a, positions
        assert ::Books::UserList.exists?(bystander_list.id)
        assert_equal 1, bystander_list.reload.user_list_items.count
      end

      test "removes lists the dashboard E2E created" do
        created = ::Books::UserList.create!(user: @user, name: "#{Prepare::CREATED_LIST_PREFIX}123", list_type: :custom)
        kept = ::Books::UserList.create!(user: @user, name: "Reading club", list_type: :custom)

        prepare

        assert_not ::Books::UserList.exists?(created.id)
        assert ::Books::UserList.exists?(kept.id)
      end

      test "empties the account's default lists but leaves other users' lists alone" do
        stray = ::Books::UserList.find_by!(user: @user, list_type: :read)
        stray.user_list_items.create!(listable: books_books(:war_and_peace))
        bystander_list = ::Books::UserList.find_by!(user: @bystander, list_type: :read)
        bystander_list.user_list_items.create!(listable: books_books(:war_and_peace))

        result = prepare
        assert result.success?, result.errors.inspect

        assert_equal 0, stray.reload.user_list_items.count
        assert_equal 1, bystander_list.reload.user_list_items.count
      end

      test "writes the manifest and creates its directory" do
        result = prepare
        assert result.success?, result.errors.inspect

        manifest = JSON.parse(File.read(@manifest_path))
        assert_equal @user.id, manifest.dig("users", "user", "id")
        assert_equal @user.email, manifest.dig("users", "user", "email")
        assert_equal result.data[:lists][:public_books], manifest.dig("lists", "public_books")
        assert manifest["generated_at"].present?
      end

      test "seeds one shared read-only ranking for the user, resets it on a rerun, and queues no job" do
        first = nil
        Sidekiq::Testing.fake! do
          # The fake queue is global and other tests leave RefreshJobs in it
          # (request_refresh_test, for one), so start from empty.
          Sidekiq::Worker.clear_all
          first = prepare
          assert first.success?, first.errors.inspect
          ::Books::RankingConfiguration.find(first.data[:read_only_ranking_id]).update!(user_shared: false, description: "edited")

          assert prepare.success?
          assert_empty Sidekiq::Worker.jobs.map { |job| job["class"] }.grep(/Ranking/)
        end

        rankings = @user.ranking_configurations.where(name: Prepare::READ_ONLY_RANKING_NAME)
        assert_equal [first.data[:read_only_ranking_id]], rankings.pluck(:id)
        assert_equal [true, nil, false], [rankings.first.user_shared, rankings.first.description, rankings.first.global]
        assert_equal first.data[:read_only_ranking_id], JSON.parse(File.read(@manifest_path))["read_only_ranking_id"]
      end

      test "clears the rate limiter" do
        @store.write("contact:127.0.0.1", 5)
        prepare
        assert_nil @store.read("contact:127.0.0.1")
      end

      test "refuses a missing account and names it" do
        result = prepare(emails: emails(member: "nobody@example.com"))

        assert_not result.success?
        assert_match(/no User for nobody@example.com/, result.errors.join)
        assert_equal "user", @admin.reload.role
      end

      test "refuses an account that holds a Stripe membership and changes nothing" do
        customer = users(:regular_user)
        result = prepare(emails: emails(member: customer.email))

        assert_not result.success?
        assert_match(/Stripe membership/, result.errors.join)
        assert_equal "user", @admin.reload.role
        assert_equal 0, @user.reviews.count
      end

      def assert_refused_and_untouched(result, pattern)
        assert_not result.success?
        assert_match(pattern, result.errors.join)
        assert_equal "user", @admin.reload.role
        assert_equal 0, @user.reviews.count
        assert_not File.exist?(@manifest_path)
      end

      test "refuses to run in production" do
        Rails.env.stubs(:production?).returns(true)
        assert_refused_and_untouched(prepare, /never runs in production/)
      end

      test "refuses an account holding a legacy membership" do
        @member.memberships.create!(source: :legacy, status: :active, current_period_end: nil)
        assert_refused_and_untouched(prepare, /legacy membership/)
      end

      test "refuses a legacy-migrated account" do
        @member.update!(legacy_migrated: true)
        assert_refused_and_untouched(prepare, /migrated from the legacy site/)
      end

      test "refuses an account with legacy v1 data" do
        @member.update!(legacy_v1_data: "{}")
        assert_refused_and_untouched(prepare, /migrated from the legacy site/)
      end

      test "refuses duplicate User rows for one email" do
        User.create!(email: @member.email.upcase)
        assert_refused_and_untouched(prepare, /2 User rows share e2e-member@example.com; refusing to guess/)
      end

      test "refuses an admin or editor in the user slot" do
        @user.update!(role: :editor)
        assert_refused_and_untouched(prepare, /is currently editor; the user\/member slots must be plain users/)
        assert_equal "editor", @user.reload.role
      end

      test "refuses duplicate emails" do
        result = prepare(emails: emails(member: @user.email))

        assert_not result.success?
        assert_match(/three different emails/, result.errors.join)
        assert_equal "user", @admin.reload.role
      end

      test "matches emails case-insensitively" do
        result = prepare(emails: emails(user: @user.email.upcase))
        assert result.success?, result.errors.inspect
        assert_equal 5, @user.reviews.count
      end

      test "fails when the Stripe sync fails and writes no manifest" do
        result = prepare(sync: stub(call: SYNC_FAILED))

        assert_not result.success?
        assert_match(/stripe: membership_monthly/, result.errors.join)
        assert_not File.exist?(@manifest_path)
      end

      test "fails the catalog preflight listing every missing slug" do
        result = prepare(required_slugs: {books: %w[war-and-peace no-such-book], books_categories: %w[no-such-genre], games_categories: []})

        assert_not result.success?
        assert_match(/Books::Book no-such-book/, result.errors.join)
        assert_match(/Books::Category no-such-genre/, result.errors.join)
        assert_not File.exist?(@manifest_path)
      end

      test "fails with a clear error when there are not enough books" do
        result = prepare(review_target: 500)

        assert_not result.success?
        assert_match(/books available/, result.errors.join)
      end

      test "removes the e2e accounts' own reviews from the scratch book" do
        scratch = books_books(:of_mice_and_men)
        @member.reviews.create!(reviewable: scratch, rating: 4)
        @admin.reviews.create!(reviewable: scratch, rating: 2)

        result = prepare
        assert result.success?, result.errors.inspect
        assert_equal 0, Review.where(reviewable: scratch).count
      end

      test "clears the corrections spec's subtitle from the scratch book but leaves a real one" do
        scratch = books_books(:of_mice_and_men)
        scratch.update!(subtitle: Services::E2e::Prepare::SCRATCH_SUBTITLE_MARKER)
        assert prepare.success?
        assert_nil scratch.reload.subtitle

        scratch.update!(subtitle: "A real subtitle")
        assert prepare.success?
        assert_equal "A real subtitle", scratch.reload.subtitle
      end

      test "fails the preflight naming a non-e2e user's review on the scratch book" do
        scratch = books_books(:of_mice_and_men)
        @bystander.reviews.create!(reviewable: scratch, rating: 3)

        result = prepare

        assert_not result.success?
        assert_match(/of-mice-and-men has 1 review\(s\) by non-e2e users: bystander@example.com/, result.errors.join)
        assert Review.where(reviewable: scratch, user: @bystander).exists?, "a human's review is reported, never deleted"
        assert_not File.exist?(@manifest_path)
      end

      test "links the scratch book to a three-level scratch location trail and makes the merge target" do
        assert prepare.success?

        book = books_books(:of_mice_and_men)
        town = ::Books::Category.find_by!(name: Prepare::LOCATION_TRAIL.first, deleted: false)
        assert CategoryItem.exists?(category: town, item: book, source: :admin)
        assert_equal Prepare::LOCATION_TRAIL.drop(1), town.ancestors.map(&:name)
        target = ::Books::Category.find_by!(name: Prepare::MERGE_TARGET_NAME, deleted: false)
        target.update!(alternative_names: ["E2E Merge Source 1"])
        assert prepare.success?
        assert_equal [], target.reload.alternative_names

        assert_no_difference -> { ::Books::Category.count } do
          assert prepare.success?
        end
      end

      # --- a list whose weight card shows "Not charged" ------------------------

      def crowd_list(details: nil)
        list = ::Books::List.create!(name: "Crowd #{SecureRandom.hex(4)}", status: :active, number_of_voters: 5_000, voter_names_unknown: true)
        ranked = RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), calculated_weight_details: details)
        [list, ranked]
      end

      test "names a crowd list whose weight already records a waiver, without recalculating" do
        list, _ranked = crowd_list(details: {"waived_penalties" => [{"dynamic_type" => "voter_names_unknown"}]})
        ::Rankings::WeightCalculator.expects(:for_ranked_list).never

        result = prepare

        assert result.success?, result.errors.inspect
        assert_equal list.id, JSON.parse(File.read(@manifest_path))["crowd_waiver_list_id"]
      end

      test "recalculates a crowd list that records no waiver yet" do
        penalty = Global::Penalty.create!(name: "Names #{SecureRandom.hex(4)}", dynamic_type: :voter_names_unknown)
        PenaltyApplication.create!(penalty: penalty, ranking_configuration: ranking_configurations(:books_global), value: 5)
        list, ranked = crowd_list

        result = prepare

        assert_equal list.id, result.data[:crowd_waiver_list_id]
        assert ranked.reload.calculated_weight_details["waived_penalties"].present?
      end

      test "reports no crowd list when none qualifies, and still succeeds" do
        result = prepare

        assert result.success?, result.errors.inspect
        manifest = JSON.parse(File.read(@manifest_path))
        assert manifest.key?("crowd_waiver_list_id")
        assert_nil manifest["crowd_waiver_list_id"]
        assert manifest.key?("single_voter_waiver_list_id")
        assert_nil manifest["single_voter_waiver_list_id"]
      end

      # --- a one-voter list whose weight card shows "Not charged" --------------

      def single_voter_list(details: nil)
        penalty = Global::Penalty.find_or_create_by!(id: ::Rankings::WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID) do |p|
          p.name = "Voters: are mostly from a single country/location"
        end
        list = ::Books::List.create!(name: "Single #{SecureRandom.hex(4)}", status: :active, number_of_voters: 1)
        ListPenalty.create!(list: list, penalty: penalty)
        ranked = RankedList.create!(list: list, ranking_configuration: ranking_configurations(:books_global), calculated_weight_details: details)
        [list, ranked, penalty]
      end

      test "names a one-voter list whose weight already records a waiver, without recalculating" do
        list, _ranked, _penalty = single_voter_list(details: {"waived_penalties" => [{"reason" => "single_voter"}]})
        ::Rankings::WeightCalculator.expects(:for_ranked_list).never

        result = prepare

        assert result.success?, result.errors.inspect
        assert_equal list.id, JSON.parse(File.read(@manifest_path))["single_voter_waiver_list_id"]
      end

      test "recalculates a one-voter list that records no waiver yet" do
        list, ranked, penalty = single_voter_list
        PenaltyApplication.create!(penalty: penalty, ranking_configuration: ranking_configurations(:books_global), value: 5)

        result = prepare

        assert_equal list.id, result.data[:single_voter_waiver_list_id]
        assert ranked.reload.calculated_weight_details["waived_penalties"].present?
      end
    end
  end
end
