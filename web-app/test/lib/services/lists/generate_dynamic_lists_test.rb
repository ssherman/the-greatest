# frozen_string_literal: true

require "test_helper"

module Services
  module Lists
    class GenerateDynamicListsTest < ActiveSupport::TestCase
      setup do
        @config = ranking_configurations(:books_year_2025)
        @books = [
          books_books(:war_and_peace),
          books_books(:crime_and_punishment),
          books_books(:combo_steinbeck),
          books_books(:got),
          books_books(:clash)
        ]

        # rank() seeds ranked_items directly; the real calculation would wipe them,
        # since prepare_lists finds no weighted lists on this fixture configuration.
        @config.stubs(:calculate_rankings).returns(
          ItemRankings::Calculator::Result.new(success?: true, data: [], errors: [])
        )
        Rankings::BulkWeightCalculator.any_instance.stubs(:call).returns(no_weight_errors)
      end

      # A clean BulkWeightCalculator#call / #call_for_ids results hash --
      # matches the real shape (see Rankings::BulkWeightCalculator#initialize)
      # so refresh_year_rankings/recalculate_primary's `results[:errors]` check
      # sees no failures.
      def no_weight_errors
        {processed: 0, updated: 0, errors: [], weights_calculated: []}
      end

      # Ranks the given books 1..N on the year configuration. The generator
      # reads ranked_items, so this stands in for a real ranking run.
      def rank(books)
        books.each_with_index do |book, index|
          ::RankedItem.create!(ranking_configuration: @config, item: book,
            rank: index + 1, score: (100 - index).to_d)
        end
      end

      def generate(**options)
        GenerateDynamicLists.call(ranking_configuration: @config,
          recalculate_primary: false, **options)
      end

      test "fails when the configuration has no year" do
        @config.update_column(:year, nil)

        result = generate

        assert_not result.success?
        assert_match(/no year/, result.errors.first)
      end

      test "fails when the domain does not support year rollups" do
        config = ranking_configurations(:books_authors_global)
        config.update_columns(year: 2025, primary_mapped_list_cutoff_limit: 10)

        result = GenerateDynamicLists.call(ranking_configuration: config,
          recalculate_primary: false)

        assert_not result.success?
        assert_match(/does not support year rollups/, result.errors.first)
      end

      test "fails when the configuration is the domain's primary configuration" do
        # The year ranking is archived so the primary can take year 2025 without
        # hitting the one-live-books-ranking-per-year unique index.
        ranking_configurations(:books_year_2025).update_column(:archived, true)
        primary = ranking_configurations(:books_global)
        primary.update_columns(year: 2025, primary_mapped_list_cutoff_limit: 100)

        result = GenerateDynamicLists.call(ranking_configuration: primary,
          recalculate_primary: false)

        assert_not result.success?
        assert_match(/primary configuration/, result.errors.first)
      end

      test "fails when the primary cutoff is unset" do
        @config.update_column(:primary_mapped_list_cutoff_limit, nil)

        result = generate

        assert_not result.success?
        assert_match(/primary cutoff/, result.errors.first)
      end

      # find_or_create_list looks up the generated List rows by
      # (auto_generated_kind, auto_generated_year) alone -- no configuration in
      # that identity -- while RankingConfiguration deliberately allows more
      # than one configuration per (type, year). Without this guard, a second
      # configuration at the same type and year would find and rewrite the
      # first configuration's lists, corrupting it silently.
      test "succeeds on a first run when no list exists yet at this kind and year" do
        rank(@books)

        assert_equal 0, ::Books::List.where(auto_generated_kind: [:year_top, :year_honorable_mention],
          auto_generated_year: 2025).count

        result = generate

        assert result.success?, result.errors.inspect
      end

      test "succeeds on a re-run by the same configuration that already owns the lists" do
        rank(@books)
        generate

        result = generate

        assert result.success?, result.errors.inspect
      end

      test "refuses to generate when a different configuration already owns the year's lists" do
        rank(@books)
        first_result = generate
        first_top = first_result.data[:top_list]
        first_overflow = first_result.data[:overflow_list]
        first_top_items = first_top.list_items.order(:position).pluck(:listable_id)
        first_overflow_items = first_overflow.list_items.order(:position).pluck(:listable_id)

        # Built inline rather than as a fixture: a shared fixture with a year
        # set is picked up by anything that scans "every year configuration of
        # a type" (the regenerate rake task, CreateNextYearConfiguration's
        # "most recent year" lookup), breaking unrelated tests that assume
        # books_year_2025 is the only one. This object lives only inside this
        # test's transaction. Archived because the database allows one live
        # global books ranking per year; the generator's ownership guard does not
        # look at the archived flag.
        rival = ::Books::RankingConfiguration.create!(
          name: "Rival Best Books of 2025",
          description: "A competing year-scoped configuration for 2025 books",
          global: true, primary: false, archived: true,
          algorithm_version: 1, exponent: 3.0, bonus_pool_percentage: 6.0, min_list_weight: 1,
          year: 2025, primary_mapped_list_cutoff_limit: 2, secondary_mapped_list_cutoff_limit: 2,
          apply_list_dates_penalty: false, inherit_penalties: false
        )
        rival_result = GenerateDynamicLists.call(ranking_configuration: rival, recalculate_primary: false)

        assert_not rival_result.success?
        assert_match(/The Best Books of 2025/, rival_result.errors.first)
        assert_match(/archive or detach/i, rival_result.errors.first)

        # The first configuration's lists and items must be untouched.
        @config.reload
        assert_equal first_top.id, @config.primary_mapped_list_id
        assert_equal first_overflow.id, @config.secondary_mapped_list_id
        assert_equal first_top_items, first_top.reload.list_items.order(:position).pluck(:listable_id)
        assert_equal first_overflow_items, first_overflow.reload.list_items.order(:position).pluck(:listable_id)

        rival.reload
        assert_nil rival.primary_mapped_list_id
        assert_nil rival.secondary_mapped_list_id
      end

      def empty_year(year)
        Services::RankingConfigurations::CreateYear.call(
          config_class: ::Books::RankingConfiguration, year: year
        ).data[:ranking_configuration]
      end

      test "a year with no active lists creates no output lists" do
        empty = empty_year(1999)

        result = GenerateDynamicLists.call(ranking_configuration: empty, recalculate_primary: false)

        assert result.success?, result.errors.inspect
        assert result.data[:skipped]
        assert_equal 0, result.data[:source_list_count]
        assert_not result.data.key?(:top_list)
        assert_equal 0, ::Books::List.where(auto_generated_year: 1999).count
      end

      test "a year that already owns output lists empties them when its lists are gone" do
        rank(@books)
        owned = generate.data[:top_list]
        assert_operator owned.list_items.count, :>, 0
        @config.ranked_items.delete_all

        result = generate

        assert result.success?, result.errors.inspect
        assert_not result.data[:skipped]
        assert_equal 0, owned.reload.list_items.count
      end

      test "generated output lists never carry covered_year" do
        rank(@books)
        first = generate
        first.data[:top_list].update_column(:covered_year, 2025)

        result = generate

        assert_nil result.data[:top_list].reload.covered_year
        assert_nil result.data[:overflow_list].reload.covered_year
      end

      test "creates both lists active on first run, named from year and cutoff" do
        rank(@books)

        result = generate

        assert result.success?, result.errors.inspect
        top = result.data[:top_list]
        overflow = result.data[:overflow_list]

        assert_equal "The 2 Greatest Books of 2025", top.name
        assert_equal "The Greatest Books of 2025 - Honorable Mention", overflow.name
        assert_equal "active", top.status
        assert_equal "active", overflow.status
        assert top.generated_year_top?
        assert overflow.generated_year_honorable_mention?
        assert_equal 2025, top.auto_generated_year
        assert_instance_of ::Books::List, top
      end

      test "writes the top window in rank order starting at position 1" do
        rank(@books)

        top = generate.data[:top_list]

        items = top.list_items.order(:position)
        assert_equal [1, 2], items.map(&:position)
        assert_equal @books.first(2).map(&:id), items.map(&:listable_id)
        assert_equal ["Books::Book", "Books::Book"], items.map(&:listable_type)
        assert items.all?(&:verified?)
      end

      test "the overflow window starts after the primary cutoff and renumbers from 1" do
        rank(@books)

        overflow = generate.data[:overflow_list]

        items = overflow.list_items.order(:position)
        assert_equal [1, 2], items.map(&:position)
        assert_equal @books[2, 2].map(&:id), items.map(&:listable_id)
      end

      test "reads items by rank, not by insertion order" do
        # Insert in ascending-id (natural) order but rank in reverse, so
        # insertion order and rank order disagree. If .order(:rank) were ever
        # dropped from top_items/overflow_items, Postgres would still return
        # these rows in roughly insertion order and this test would catch it.
        @books.each_with_index do |book, index|
          ::RankedItem.create!(ranking_configuration: @config, item: book,
            rank: @books.size - index, score: (100 - index).to_d)
        end

        result = generate
        top = result.data[:top_list]
        overflow = result.data[:overflow_list]

        assert_equal [@books[4].id, @books[3].id],
          top.list_items.order(:position).map(&:listable_id)
        assert_equal [@books[2].id, @books[1].id],
          overflow.list_items.order(:position).map(&:listable_id)
      end

      test "the secondary cutoff drops the tail" do
        rank(@books)

        assert_equal 2, generate.data[:overflow_count]
        assert_equal 5, @config.ranked_items.count
      end

      test "a nil secondary cutoff means uncapped" do
        rank(@books)
        @config.update_column(:secondary_mapped_list_cutoff_limit, nil)

        assert_equal 3, generate.data[:overflow_count]
      end

      test "carries the source rank and score in item metadata" do
        rank(@books)

        item = generate.data[:top_list].list_items.order(:position).first

        assert_equal 1, item.metadata["source_rank"]
        assert_equal 100.0, item.metadata["source_score"]
      end

      test "rewrites items rather than appending on a second run" do
        rank(@books)
        generate

        ::RankedItem.where(ranking_configuration: @config).delete_all
        rank(@books.reverse)
        result = generate

        top = result.data[:top_list]
        assert_equal 2, top.list_items.count
        assert_equal @books.last(2).reverse.map(&:id),
          top.list_items.order(:position).map(&:listable_id)
      end

      test "finds the same lists on a second run rather than creating new ones" do
        rank(@books)
        first = generate.data[:top_list]

        second = generate.data[:top_list]

        assert_equal first.id, second.id
        assert_equal 1, ::Books::List.where(auto_generated_kind: :year_top,
          auto_generated_year: 2025).count
      end

      test "finds a renamed list by kind and year, not by name" do
        rank(@books)
        top = generate.data[:top_list]
        top.update!(name: "Something Else Entirely")

        assert_equal top.id, generate.data[:top_list].id
      end

      test "points the configuration at the lists it generated" do
        rank(@books)

        result = generate

        @config.reload
        assert_equal result.data[:top_list].id, @config.primary_mapped_list_id
        assert_equal result.data[:overflow_list].id, @config.secondary_mapped_list_id
      end

      test "leaves name and description alone on a second run" do
        rank(@books)
        top = generate.data[:top_list]
        top.update!(name: "Curated Name", description: "Curated description")

        generate

        top.reload
        assert_equal "Curated Name", top.name
        assert_equal "Curated description", top.description
      end

      test "leaves status alone on a second run" do
        rank(@books)
        top = generate.data[:top_list]
        top.update!(status: :unapproved)

        generate

        assert_equal "unapproved", top.reload.status
      end

      test "asserts every weight-affecting field on both lists" do
        rank(@books)

        result = generate

        [result.data[:top_list], result.data[:overflow_list]].each do |list|
          assert_equal 1, list.num_years_covered
          assert_equal 2025, list.year_published
          assert_equal false, list.voter_count_unknown
          assert_equal false, list.voter_count_estimated
          assert_equal true, list.voter_names_unknown
          assert_equal false, list.high_quality_source
          assert_equal false, list.category_specific
          assert_equal false, list.location_specific
          assert_equal false, list.creator_specific
        end
      end

      test "number_of_voters counts active source lists only" do
        rank(@books)
        active = lists(:basic_list)
        active.update!(status: :active)
        inactive = lists(:another_list)
        inactive.update!(status: :unapproved)
        ::RankedList.create!(list: active, ranking_configuration: @config)
        ::RankedList.create!(list: inactive, ranking_configuration: @config)

        result = generate

        assert_equal 1, result.data[:source_list_count]
        assert_equal 1, result.data[:top_list].number_of_voters
      end

      # This is the 2024/2023 shape from production: penalties totalled 190%, capped
      # at 100%, and the list weighed 0 while holding 1,114 items.
      test "repairs a list left with unknown voter count" do
        rank(@books)
        broken = ::Books::List.create!(
          name: "Hand-made overflow", status: :active,
          auto_generated_kind: :year_honorable_mention, auto_generated_year: 2025,
          voter_count_unknown: true
        )

        generate

        assert_equal false, broken.reload.voter_count_unknown
      end

      # Books dropped the high-quality boost on 2026-12-04. A books list that
      # still carries the flag from earlier runs loses it on the next one.
      test "clears the high-quality flag on a books list that still carries it" do
        rank(@books)
        flagged = ::Books::List.create!(
          name: "Earlier top list", status: :active,
          auto_generated_kind: :year_top, auto_generated_year: 2025,
          high_quality_source: true
        )

        generate

        assert_equal false, flagged.reload.high_quality_source
      end

      # Real data: 50 books lists carry a `url` with a leading space, which fails
      # List's format validation. update_columns is the only way to create that
      # state in a test -- it skips validations, same as the bad data's original
      # write must have. assert_fields must still succeed and still assert its
      # fields on a list like this, or a config that happens to adopt one of
      # these 50 breaks on every regeneration run, not just the first.
      test "asserts fields on a list with a pre-existing invalid url" do
        rank(@books)
        broken = ::Books::List.create!(
          name: "Hand-made overflow", status: :active,
          auto_generated_kind: :year_honorable_mention, auto_generated_year: 2025
        )
        broken.update_columns(url: " https://example.com")
        assert_not broken.valid?

        result = generate

        assert result.success?, result.errors.inspect
        broken.reload
        assert_equal " https://example.com", broken.url
        assert_equal 1, broken.num_years_covered
        assert_equal 2025, broken.year_published
        assert_equal false, broken.voter_count_unknown
        assert_equal false, broken.high_quality_source
      end

      test "tags only the overflow list as an honorable mention" do
        rank(@books)
        penalty = penalties(:honorable_mention_penalty)

        result = generate

        assert_includes result.data[:overflow_list].penalties, penalty
        assert_not_includes result.data[:top_list].penalties, penalty
      end

      test "does not duplicate penalty tags across runs" do
        rank(@books)
        generate

        overflow = generate.data[:overflow_list]

        assert_equal overflow.penalties.count, overflow.penalties.distinct.count
      end

      # Time scope is the dynamic num_years_covered global's job in every domain now;
      # the books static that used to be tagged here is gone. assert_fields already
      # sets num_years_covered: 1, which is all the dynamic penalty reads.
      test "does not tag the rollups with a static time-scope penalty" do
        rank(@books)

        result = generate

        [result.data[:top_list], result.data[:overflow_list]].each do |list|
          assert_empty list.penalties.static.where(category: :list_time_scope),
            "#{list.name} carries a static time-scope tag"
          assert_equal 1, list.num_years_covered
        end
      end

      # Attaching the tag is a fact about the list. Choosing what it is worth is an
      # editorial judgement, so the generator never creates a PenaltyApplication.
      test "never creates a penalty application" do
        rank(@books)
        before = ::PenaltyApplication.count

        generate

        assert_equal before, ::PenaltyApplication.count
      end

      test "joins both lists to the domain's primary configuration" do
        rank(@books)

        result = generate

        main = ::Books::RankingConfiguration.default_primary
        [result.data[:top_list], result.data[:overflow_list]].each do |list|
          assert_equal main, list.ranked_lists.sole.ranking_configuration
        end
      end

      test "repairs a missing ranked list on a later run" do
        rank(@books)
        top = generate.data[:top_list]
        top.ranked_lists.delete_all

        generate

        assert_equal 1, top.reload.ranked_lists.count
      end

      # The brief's version of this test sequences bulk.expects(:call) before
      # Rankings::BulkWeightCalculator.expects(:new).with(@config).returns(bulk)
      # -- impossible, since #call can't be expected on an object #new hasn't
      # returned yet. Beyond the ordering, mocking .new with a strict .with(@config)
      # also collides with recalculate_primary's own Rankings::BulkWeightCalculator.new(main)
      # call later in the same run (main != @config here, since books_year_2025 is
      # not the primary) -- that second call would be "unexpected invocation" against
      # an expectation scoped to @config. Recording invocation order with plain
      # stubs sidesteps both problems and is more robust than a Mocha::Sequence: it
      # doesn't care how many times ranked_items is read (once for the top window,
      # once for overflow), only that both come after the weight and rank recalculation.
      test "recalculates the year configuration's weights and rankings before reading them" do
        call_order = []

        Rankings::BulkWeightCalculator.any_instance.stubs(:call).with {
          call_order << :bulk_weight_call
          true
        }.returns(no_weight_errors)
        @config.stubs(:calculate_rankings).with {
          call_order << :calculate_rankings
          true
        }.returns(ItemRankings::Calculator::Result.new(success?: true, data: [], errors: []))
        @config.stubs(:ranked_items).with {
          call_order << :ranked_items
          true
        }.returns(::RankedItem.none)

        GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)

        assert_equal [:bulk_weight_call, :calculate_rankings, :ranked_items], call_order.first(3)
      end

      test "fails when the year ranking calculation fails" do
        @config.stubs(:calculate_rankings).returns(
          ItemRankings::Calculator::Result.new(success?: false, data: nil, errors: ["boom"])
        )

        result = GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)

        assert_not result.success?
        assert_match(/boom/, result.errors.first)
      end

      # BulkWeightCalculator never raises for a single list's failure -- it
      # rescues per-list and pushes into results[:errors], then #call returns
      # normally either way. Without checking that hash, every weight
      # calculation could fail here and calculate_rankings would still run
      # "successfully" against stale weights, publishing a plausible but wrong
      # rollup with no error anywhere.
      test "fails when weight calculation errors during the year configuration pass" do
        Rankings::BulkWeightCalculator.any_instance.stubs(:call).returns(
          {processed: 1, updated: 0,
           errors: [{ranked_list_id: 42, list_name: "Some List", error: "unsupported algorithm_version"}],
           weights_calculated: []}
        )

        result = GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)

        assert_not result.success?
        assert_match(/unsupported algorithm_version/, result.errors.first)
      end

      test "recalculates only the two affected rows on the primary configuration" do
        rank(@books)
        captured = nil
        Rankings::BulkWeightCalculator.any_instance.stubs(:call_for_ids).with { |ids|
          captured = ids
          true
        }.returns(no_weight_errors)

        result = GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)

        expected = [result.data[:top_list], result.data[:overflow_list]]
          .flat_map { |list| list.ranked_lists.pluck(:id) }
        assert_equal expected.sort, captured.sort
      end

      # Same shape as the year-configuration pass above, but for the later
      # call_for_ids refresh of the two generated lists on the primary
      # configuration in recalculate_primary.
      test "fails when weight calculation errors recalculating the primary configuration" do
        rank(@books)
        Rankings::BulkWeightCalculator.any_instance.stubs(:call_for_ids).returns(
          {processed: 1, updated: 0,
           errors: [{ranked_list_id: 99, list_name: "Primary List", error: "kaboom"}],
           weights_calculated: []}
        )

        result = GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)

        assert_not result.success?
        assert_match(/kaboom/, result.errors.first)
      end

      test "requests a refresh of the primary configuration" do
        rank(@books)
        main = ::Books::RankingConfiguration.default_primary
        ::Services::RankingConfigurations::RequestRefresh.expects(:call).with(config: main).once

        GenerateDynamicLists.call(ranking_configuration: @config)
      end

      test "skips the primary refresh when asked to" do
        rank(@books)
        ::Services::RankingConfigurations::RequestRefresh.expects(:call).never

        GenerateDynamicLists.call(ranking_configuration: @config, recalculate_primary: false)
      end
    end
  end
end
