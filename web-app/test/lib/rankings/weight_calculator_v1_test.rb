# frozen_string_literal: true

require "test_helper"

module Rankings
  class WeightCalculatorV1Test < ActiveSupport::TestCase
    def setup
      @books_ranked_list = ranked_lists(:books_ranked_list)
      @books_list = @books_ranked_list.list
      @books_config = @books_ranked_list.ranking_configuration
      @calculator = WeightCalculatorV1.new(@books_ranked_list)
    end

    # Test basic weight calculation without penalties
    test "calculates base weight when no penalties applied" do
      # Create a fresh music albums config to avoid fixture interference
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Clean Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create a list with no penalties
      clean_list = Music::Albums::List.create!(
        name: "Clean Test List",
        status: :approved,
        high_quality_source: false
      )

      clean_ranked_list = RankedList.create!(
        list: clean_list,
        ranking_configuration: test_config
      )

      calculator = WeightCalculatorV1.new(clean_ranked_list)
      weight = calculator.call

      # Should be base weight (100) minus nothing, but respecting minimum
      expected_weight = [100, test_config.min_list_weight].max
      assert_equal expected_weight, weight
      assert_equal weight, clean_ranked_list.reload.weight
    end

    # Test penalty calculation from existing fixtures
    test "applies penalties from list penalty associations" do
      # The books_list fixture has several penalties through list_penalties
      @books_ranked_list.weight
      new_weight = @calculator.call

      # Should be different from original (fixtures show weight: 10, but we'll recalculate)
      refute_nil new_weight
      assert_kind_of Integer, new_weight

      # Weight should be saved to the ranked_list
      assert_equal new_weight, @books_ranked_list.reload.weight
    end

    # Test high quality source bonus
    test "applies quality source bonus reducing penalties" do
      # Create fresh music albums config to avoid fixture interference
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Quality Bonus Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create two identical lists, one high quality, one not
      regular_list = Music::Albums::List.create!(
        name: "Regular List",
        status: :approved,
        high_quality_source: false
      )

      high_quality_list = Music::Albums::List.create!(
        name: "High Quality List",
        status: :approved,
        high_quality_source: true
      )

      # Create a penalty to apply to both
      test_penalty = Music::Penalty.create!(
        type: "Music::Penalty",
        name: "Test Penalty"
      )

      PenaltyApplication.create!(
        penalty: test_penalty,
        ranking_configuration: test_config,
        value: 30
      )

      # Apply penalty to both lists
      ListPenalty.create!(list: regular_list, penalty: test_penalty)
      ListPenalty.create!(list: high_quality_list, penalty: test_penalty)

      regular_ranked_list = RankedList.create!(
        list: regular_list,
        ranking_configuration: test_config
      )

      high_quality_ranked_list = RankedList.create!(
        list: high_quality_list,
        ranking_configuration: test_config
      )

      regular_weight = WeightCalculatorV1.new(regular_ranked_list).call
      high_quality_weight = WeightCalculatorV1.new(high_quality_ranked_list).call

      # High quality list should have higher weight (less penalty applied)
      assert_operator high_quality_weight, :>, regular_weight
    end

    # Test minimum weight floor
    test "enforces minimum weight floor" do
      # Create a list with extreme penalties that would go below minimum
      extreme_penalty_list = Books::List.create!(
        name: "Extreme Penalty List",
        status: :approved,
        high_quality_source: false
      )

      extreme_penalty = Books::Penalty.create!(
        type: "Books::Penalty",
        name: "Extreme Penalty"
      )

      PenaltyApplication.create!(
        penalty: extreme_penalty,
        ranking_configuration: @books_config,
        value: 99  # 99% penalty should floor at minimum
      )

      ListPenalty.create!(list: extreme_penalty_list, penalty: extreme_penalty)

      extreme_ranked_list = RankedList.create!(
        list: extreme_penalty_list,
        ranking_configuration: @books_config
      )

      weight = WeightCalculatorV1.new(extreme_ranked_list).call

      # Should not go below minimum weight
      assert_equal @books_config.min_list_weight, weight
    end

    # Test voter count penalty calculation
    test "calculates voter count penalty with power curve" do
      # Create fresh music albums ranking configuration to avoid fixture interference
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Voter Penalty Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create music albums lists with different voter counts
      few_voters_list = Music::Albums::List.create!(
        name: "Few Voters List",
        status: :approved,
        number_of_voters: 2  # Below median
      )

      many_voters_list = Music::Albums::List.create!(
        name: "Many Voters List",
        status: :approved,
        number_of_voters: 100  # Well above median
      )

      one_voter_list = Music::Albums::List.create!(
        name: "One Voter List",
        status: :approved,
        number_of_voters: 1  # Minimum
      )

      # Create a dynamic voter penalty
      voter_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Low Voter Count Penalty",
        dynamic_type: :number_of_voters
      )

      PenaltyApplication.create!(
        penalty: voter_penalty,
        ranking_configuration: test_config,
        value: 20
      )

      few_voters_ranked = RankedList.create!(list: few_voters_list, ranking_configuration: test_config)
      many_voters_ranked = RankedList.create!(list: many_voters_list, ranking_configuration: test_config)
      one_voter_ranked = RankedList.create!(list: one_voter_list, ranking_configuration: test_config)

      # Check median calculation: [1, 2, 100] -> median = 2
      median = test_config.median_voter_count
      assert_equal 2, median, "Median should be 2 for voters [1, 2, 100]"

      few_voters_weight = WeightCalculatorV1.new(few_voters_ranked).call
      many_voters_weight = WeightCalculatorV1.new(many_voters_ranked).call
      one_voter_weight = WeightCalculatorV1.new(one_voter_ranked).call

      # Many voters (100) should have highest weight (no penalty since > median of 2)
      # Few voters (2) are at the median so get minimal penalty (power curve gives 0)
      # One voter should have maximum penalty
      assert_equal 100, many_voters_weight, "Many voters should get no penalty (weight = 100)"
      assert_equal 100, few_voters_weight, "Few voters at median get no penalty due to power curve (weight = 100)"
      assert_operator one_voter_weight, :<, 100, "One voter should get significant penalty (weight < 100)"

      # The key test: one voter should have significantly lower weight than the others
      assert_operator one_voter_weight, :<, few_voters_weight, "One voter should have lower weight than few voters"
      assert_operator one_voter_weight, :<, many_voters_weight, "One voter should have lower weight than many voters"
    end

    # Test attribute-based penalties
    test "applies penalties based on list attributes" do
      category_specific_list = Books::List.create!(
        name: "Category Specific List",
        status: :approved,
        category_specific: true
      )

      location_specific_list = Books::List.create!(
        name: "Location Specific List",
        status: :approved,
        location_specific: true
      )

      unknown_voters_list = Books::List.create!(
        name: "Unknown Voters List",
        status: :approved,
        voter_names_unknown: true,
        voter_count_unknown: true
      )

      # Create penalties that match the attribute names
      category_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Category Specific Bias",
        dynamic_type: :category_specific
      )

      location_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Location Specific Bias",
        dynamic_type: :location_specific
      )

      unknown_names_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Unknown Voter Names",
        dynamic_type: :voter_names_unknown
      )

      unknown_count_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Unknown Voter Count",
        dynamic_type: :voter_count_unknown
      )

      # Create penalty applications
      [category_penalty, location_penalty, unknown_names_penalty, unknown_count_penalty].each do |penalty|
        PenaltyApplication.create!(
          penalty: penalty,
          ranking_configuration: @books_config,
          value: 15
        )
      end

      # Create clean list for comparison
      clean_list = Books::List.create!(
        name: "Clean List",
        status: :approved,
        category_specific: false,
        location_specific: false,
        voter_names_unknown: false,
        voter_count_unknown: false
      )

      # Create ranked lists
      category_ranked = RankedList.create!(list: category_specific_list, ranking_configuration: @books_config)
      location_ranked = RankedList.create!(list: location_specific_list, ranking_configuration: @books_config)
      unknown_ranked = RankedList.create!(list: unknown_voters_list, ranking_configuration: @books_config)
      clean_ranked = RankedList.create!(list: clean_list, ranking_configuration: @books_config)

      category_weight = WeightCalculatorV1.new(category_ranked).call
      location_weight = WeightCalculatorV1.new(location_ranked).call
      unknown_weight = WeightCalculatorV1.new(unknown_ranked).call
      clean_weight = WeightCalculatorV1.new(clean_ranked).call

      # Lists with issues should have lower weights than clean list
      assert_operator clean_weight, :>, category_weight
      assert_operator clean_weight, :>, location_weight
      assert_operator clean_weight, :>, unknown_weight
    end

    # Test penalty percentage cap at 100%
    test "caps total penalty percentage at 100%" do
      extreme_penalty_list = Books::List.create!(
        name: "Multiple Extreme Penalties List",
        status: :approved
      )

      # Create multiple high-value penalties
      penalties = []
      3.times do |i|
        penalty = Global::Penalty.create!(
          type: "Global::Penalty",
          name: "Extreme Penalty #{i}"
        )

        PenaltyApplication.create!(
          penalty: penalty,
          ranking_configuration: @books_config,
          value: 60  # 3 x 60% = 180%, should be capped at 100%
        )

        ListPenalty.create!(list: extreme_penalty_list, penalty: penalty)
        penalties << penalty
      end

      extreme_ranked = RankedList.create!(list: extreme_penalty_list, ranking_configuration: @books_config)
      weight = WeightCalculatorV1.new(extreme_ranked).call

      # Should floor at minimum weight since 100% penalty would make weight 0
      assert_equal @books_config.min_list_weight, weight
    end

    # Test that both cross-media and media-specific penalties are applied
    test "applies both cross-media and music-specific penalties to music configuration" do
      # Create fresh test data to avoid fixture conflicts
      music_config = Music::Albums::RankingConfiguration.create!(
        name: "Test Music Albums Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Apply both cross-media and music-specific penalties to our test configuration
      cross_media_penalty = penalties(:global_penalty)  # This is a cross-media penalty (Global::Penalty)
      music_penalty = penalties(:music_penalty)         # This is a music-specific penalty (Music::Penalty) - dynamic

      PenaltyApplication.create!(penalty: cross_media_penalty, ranking_configuration: music_config, value: 15)
      PenaltyApplication.create!(penalty: music_penalty, ranking_configuration: music_config, value: 20)

      # Create a static music penalty for list attachment
      static_music_penalty = Music::Penalty.create!(
        name: "Static Music Penalty #{SecureRandom.hex(4)}",
        description: "A static music penalty for testing"
      )

      # Create a fresh music albums list with penalties
      music_list = Music::Albums::List.create!(
        name: "Test Music Albums List #{SecureRandom.hex(4)}",
        status: :approved,
        high_quality_source: false,
        number_of_voters: 150
      )

      # Associate static penalties with the list
      # Note: Only static penalties can be directly attached via ListPenalty
      # Dynamic penalties are applied automatically during weight calculation
      ListPenalty.create!(list: music_list, penalty: cross_media_penalty)
      ListPenalty.create!(list: music_list, penalty: static_music_penalty)

      # Create ranked list
      music_ranked_list = RankedList.create!(
        list: music_list,
        ranking_configuration: music_config
      )

      calculator = WeightCalculatorV1.new(music_ranked_list)

      # Verify the configuration has both cross-media and music-specific penalty applications
      applied_penalties = music_config.penalty_applications.includes(:penalty)
      cross_media_penalty_apps = applied_penalties.joins(:penalty).where(penalties: {type: "Global::Penalty"})
      music_specific_penalty_apps = applied_penalties.joins(:penalty).where(penalties: {type: "Music::Penalty"})

      assert_operator cross_media_penalty_apps.count, :>, 0, "Should have cross-media penalties via penalty_applications"
      assert_operator music_specific_penalty_apps.count, :>, 0, "Should have music-specific penalties via penalty_applications"

      # Verify the list has penalty associations (list-level penalties)
      list_penalties = music_list.list_penalties.includes(:penalty)
      list_cross_media_penalties = list_penalties.joins(:penalty).where(penalties: {type: "Global::Penalty"})
      list_music_penalties = list_penalties.joins(:penalty).where(penalties: {type: "Music::Penalty"})

      assert_operator list_cross_media_penalties.count, :>, 0, "Should have cross-media penalties via list_penalties"
      assert_operator list_music_penalties.count, :>, 0, "Should have music-specific penalties via list_penalties"

      # Calculate weight
      weight = calculator.call

      # Verify weight calculation
      refute_nil weight
      assert_kind_of Integer, weight
      assert_operator weight, :>=, music_config.min_list_weight

      # Verify weight is less than base due to penalties
      base_weight = 100
      assert_operator weight, :<=, base_weight, "Weight should not exceed base weight"

      # Since we have both cross-media AND music-specific penalties at both levels,
      # weight should definitely be less than base (don't calculate exact due to dynamic penalties)
      assert_operator weight, :<, base_weight, "Weight should be reduced due to cross-media + music-specific penalties"

      # Verify weight was saved
      assert_equal weight, music_ranked_list.reload.weight
    end

    # Test median voter count calculation and usage in penalty calculation
    test "calculates median voter count from ranking configuration lists" do
      # Create a fresh ranking configuration
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Test Median Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create lists with different voter counts
      lists_data = [
        {voters: 10, name: "List 10 voters"},
        {voters: 25, name: "List 25 voters"},
        {voters: 50, name: "List 50 voters"},
        {voters: 100, name: "List 100 voters"},
        {voters: 1, name: "List 1 voter A"},
        {voters: 1, name: "List 1 voter B"},  # Should be condensed to single 1
        {voters: nil, name: "List no voters"}  # Should be excluded
      ]

      lists_data.each do |data|
        list = Music::Albums::List.create!(
          name: "#{data[:name]} #{SecureRandom.hex(4)}",
          status: :approved,
          number_of_voters: data[:voters]
        )

        RankedList.create!(
          list: list,
          ranking_configuration: test_config
        )
      end

      # Test median calculation
      # Original numbers: [1, 1, 10, 25, 50, 100]
      # After condensing 1s: [10, 25, 50, 100, 1]
      # Sorted: [1, 10, 25, 50, 100]
      # Median of 5 numbers (odd): middle element = 25
      median = test_config.median_voter_count
      assert_equal 25, median

      # Create a list with low voter count to test penalty calculation
      low_voter_list = Music::Albums::List.create!(
        name: "Low Voter List #{SecureRandom.hex(4)}",
        status: :approved,
        number_of_voters: 5
      )

      low_voter_ranked_list = RankedList.create!(
        list: low_voter_list,
        ranking_configuration: test_config
      )

      # Add a voter count penalty
      voter_penalty = penalties(:dynamic_penalty)  # This is a number_of_voters dynamic penalty
      PenaltyApplication.create!(penalty: voter_penalty, ranking_configuration: test_config, value: 30)

      calculator = WeightCalculatorV1.new(low_voter_ranked_list)
      weight = calculator.call

      # The list should get a penalty because it has only 5 voters compared to median of 25
      assert_operator weight, :<, 100, "List with low voter count should have weight penalty"
    end

    # Test integration with existing fixtures
    test "works with existing fixture data" do
      # Test that the calculator works with the existing books_ranked_list fixture
      # binding.break
      weight = @calculator.call

      refute_nil weight
      assert_kind_of Integer, weight
      assert_operator weight, :>=, @books_config.min_list_weight

      # Verify weight was saved to the model
      assert_equal weight, @books_ranked_list.reload.weight
    end

    # Test temporal coverage penalty calculation for music
    test "calculates temporal coverage penalty for music lists" do
      # Create fresh music albums ranking configuration
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Temporal Penalty Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create music lists with different year coverage
      decade_list = Music::Albums::List.create!(
        name: "Best Albums of the 2010s",
        status: :approved,
        num_years_covered: 10  # Decade list
      )

      single_year_list = Music::Albums::List.create!(
        name: "Best Albums of 2020",
        status: :approved,
        num_years_covered: 1  # Single year
      )

      full_coverage_list = Music::Albums::List.create!(
        name: "Greatest Albums of All Time",
        status: :approved,
        num_years_covered: nil  # No temporal restriction
      )

      # Create a temporal coverage penalty
      temporal_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Limited Temporal Coverage",
        dynamic_type: :num_years_covered
      )

      PenaltyApplication.create!(
        penalty: temporal_penalty,
        ranking_configuration: test_config,
        value: 25  # 25% max penalty
      )

      # Create ranked lists
      decade_ranked = RankedList.create!(list: decade_list, ranking_configuration: test_config)
      single_year_ranked = RankedList.create!(list: single_year_list, ranking_configuration: test_config)
      full_coverage_ranked = RankedList.create!(list: full_coverage_list, ranking_configuration: test_config)

      # Calculate weights
      decade_weight = WeightCalculatorV1.new(decade_ranked).call
      single_year_weight = WeightCalculatorV1.new(single_year_ranked).call
      full_coverage_weight = WeightCalculatorV1.new(full_coverage_ranked).call

      # Full coverage (nil num_years_covered) should have no penalty
      assert_equal 100, full_coverage_weight, "Full coverage list should have no temporal penalty"

      # Single year should have more penalty than decade
      assert_operator single_year_weight, :<, decade_weight, "Single year list should have more penalty than decade list"
      assert_operator decade_weight, :<, full_coverage_weight, "Decade list should have some penalty compared to full coverage"

      # All weights should be reasonable (not zero or negative)
      assert_operator single_year_weight, :>, 0, "Single year weight should be positive"
      assert_operator decade_weight, :>, 0, "Decade weight should be positive"
    end

    # Test music year range calculation with actual data
    test "calculates music year range from actual album and song data" do
      # Skip if no music data exists
      skip "No music data available" if Music::Album.where.not(release_year: nil).empty? && Music::Song.where.not(release_year: nil).empty?

      # Create a test music list to get access to the calculator methods
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Year Range Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Year Range Test List",
        status: :approved,
        num_years_covered: 10
      )

      test_ranked_list = RankedList.create!(list: test_list, ranking_configuration: test_config)
      calculator = WeightCalculatorV1.new(test_ranked_list)

      # Use send to access private method for testing
      year_range = calculator.send(:calculate_music_year_range)

      # Should be a reasonable number based on actual data
      assert_kind_of Integer, year_range
      assert_operator year_range, :>, 0, "Year range should be positive"
      assert_operator year_range, :<=, 200, "Year range should be reasonable (not more than 200 years)"

      # Verify it's calculated from actual data, not fallback
      album_years = Music::Album.where.not(release_year: nil).pluck(:release_year)
      song_years = Music::Song.where.not(release_year: nil).pluck(:release_year)
      all_years = (album_years + song_years).compact

      unless all_years.empty?
        expected_range = all_years.max - all_years.min + 1
        expected_range = [expected_range, Date.current.year - all_years.min + 1].max
        assert_equal expected_range, year_range, "Year range should match calculated range from actual data"
      end
    end

    # Test temporal penalty power curve calculation
    test "applies power curve to temporal coverage penalties" do
      # Create test configuration
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Power Curve Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create temporal penalty
      temporal_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Temporal Coverage Power Curve Test",
        dynamic_type: :num_years_covered
      )

      PenaltyApplication.create!(
        penalty: temporal_penalty,
        ranking_configuration: test_config,
        value: 40  # 40% max penalty
      )

      # Create lists with different coverage ratios
      # Assuming music year range is around 40 years (1985-2025 from earlier test)
      quarter_coverage_list = Music::Albums::List.create!(
        name: "Quarter Coverage List",
        status: :approved,
        num_years_covered: 10  # ~25% of total range
      )

      half_coverage_list = Music::Albums::List.create!(
        name: "Half Coverage List",
        status: :approved,
        num_years_covered: 20  # ~50% of total range
      )

      # Create ranked lists
      quarter_ranked = RankedList.create!(list: quarter_coverage_list, ranking_configuration: test_config)
      half_ranked = RankedList.create!(list: half_coverage_list, ranking_configuration: test_config)

      # Calculate weights
      quarter_weight = WeightCalculatorV1.new(quarter_ranked).call
      half_weight = WeightCalculatorV1.new(half_ranked).call

      # Half coverage should have higher weight than quarter coverage (less penalty)
      assert_operator half_weight, :>, quarter_weight, "Half coverage should have less penalty than quarter coverage"

      # Both should have some penalty (weight < 100)
      assert_operator quarter_weight, :<, 100, "Quarter coverage should have penalty"
      assert_operator half_weight, :<, 100, "Half coverage should have penalty"

      # Verify power curve effect: penalty difference should be non-linear
      # (this is a qualitative test since exact values depend on actual music data)
      penalty_difference = half_weight - quarter_weight
      assert_operator penalty_difference, :>, 0, "Power curve should create meaningful penalty differences"
    end

    # Test that temporal penalties are only applied when num_years_covered is present
    test "skips temporal penalty when num_years_covered is nil" do
      # Create test configuration with temporal penalty
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Nil Coverage Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      temporal_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Temporal Penalty Should Be Skipped",
        dynamic_type: :num_years_covered
      )

      PenaltyApplication.create!(
        penalty: temporal_penalty,
        ranking_configuration: test_config,
        value: 50  # High penalty that should be skipped
      )

      # Create list without temporal coverage
      unlimited_list = Music::Albums::List.create!(
        name: "Unlimited Time Coverage List",
        status: :approved,
        num_years_covered: nil  # No temporal restriction
      )

      unlimited_ranked = RankedList.create!(list: unlimited_list, ranking_configuration: test_config)
      weight = WeightCalculatorV1.new(unlimited_ranked).call

      # Should have full weight since temporal penalty is skipped
      assert_equal 100, weight, "List with nil num_years_covered should skip temporal penalty"
    end

    # Test temporal penalty combined with other penalties
    test "combines temporal penalty with other penalty types" do
      # Create test configuration
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Combined Penalties Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      # Create multiple penalty types
      temporal_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Temporal Coverage Penalty",
        dynamic_type: :num_years_covered
      )

      static_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Static Test Penalty"
        # No dynamic_type = static penalty
      )

      category_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Category Specific Penalty",
        dynamic_type: :category_specific
      )

      # Apply all penalties to configuration
      PenaltyApplication.create!(penalty: temporal_penalty, ranking_configuration: test_config, value: 15)
      PenaltyApplication.create!(penalty: static_penalty, ranking_configuration: test_config, value: 10)
      PenaltyApplication.create!(penalty: category_penalty, ranking_configuration: test_config, value: 12)

      # Create list with multiple penalty triggers
      multi_penalty_list = Music::Albums::List.create!(
        name: "Multiple Penalties List",
        status: :approved,
        num_years_covered: 5,  # Temporal penalty trigger
        category_specific: true  # Category penalty trigger
      )

      # Associate static penalty with list
      ListPenalty.create!(list: multi_penalty_list, penalty: static_penalty)

      # Create clean list for comparison
      clean_list = Music::Albums::List.create!(
        name: "Clean Comparison List",
        status: :approved,
        num_years_covered: nil,  # No temporal penalty
        category_specific: false  # No category penalty
      )

      # Create ranked lists
      multi_penalty_ranked = RankedList.create!(list: multi_penalty_list, ranking_configuration: test_config)
      clean_ranked = RankedList.create!(list: clean_list, ranking_configuration: test_config)

      # Calculate weights
      multi_penalty_weight = WeightCalculatorV1.new(multi_penalty_ranked).call
      clean_weight = WeightCalculatorV1.new(clean_ranked).call

      # Multi-penalty list should have significantly lower weight
      assert_operator multi_penalty_weight, :<, clean_weight, "List with multiple penalties should have lower weight"

      # Multi-penalty weight should still be reasonable (not zero)
      assert_operator multi_penalty_weight, :>, 0, "Combined penalties should not zero out weight"
      assert_operator multi_penalty_weight, :>=, test_config.min_list_weight, "Should respect minimum weight floor"

      # Clean list should have full weight (only gets static penalty if associated)
      assert_equal 100, clean_weight, "Clean list should have full weight"
    end

    test "populates calculated_weight_details with correct structure" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Details Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 10
      )

      test_list = Music::Albums::List.create!(
        name: "Details Test List",
        status: :approved,
        high_quality_source: false
      )

      test_ranked_list = RankedList.create!(
        list: test_list,
        ranking_configuration: test_config
      )

      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details

      assert_not_nil details
      assert_equal 1, details["calculation_version"]
      assert_not_nil details["timestamp"]
      assert_not_nil details["base_values"]
      assert_not_nil details["penalties"]
      assert_not_nil details["penalty_summary"]
      assert_not_nil details["quality_bonus"]
      assert_not_nil details["final_calculation"]
    end

    test "captures base values in calculated_weight_details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Base Values Test Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 5
      )

      test_list = Music::Albums::List.create!(
        name: "Base Values Test List",
        status: :approved,
        high_quality_source: true
      )

      test_ranked_list = RankedList.create!(
        list: test_list,
        ranking_configuration: test_config
      )

      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      base_values = test_ranked_list.reload.calculated_weight_details["base_values"]

      assert_equal 100, base_values["base_weight"]
      assert_equal 5, base_values["minimum_weight"]
      assert_equal true, base_values["high_quality_source"]
    end

    test "captures static penalties in calculated_weight_details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Static Penalty Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Static Penalty Details List",
        status: :approved
      )

      static_penalty = Music::Penalty.create!(
        type: "Music::Penalty",
        name: "Test Static Penalty"
      )

      PenaltyApplication.create!(
        penalty: static_penalty,
        ranking_configuration: test_config,
        value: 20
      )

      ListPenalty.create!(list: test_list, penalty: static_penalty)

      test_ranked_list = RankedList.create!(
        list: test_list,
        ranking_configuration: test_config
      )

      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details
      static_penalties = details["penalties"].select { |p| p["source"] == "static" }

      assert_equal 1, static_penalties.size
      penalty_detail = static_penalties.first
      assert_equal static_penalty.id, penalty_detail["penalty_id"]
      assert_equal "Test Static Penalty", penalty_detail["penalty_name"]
      assert_equal 20, penalty_detail["value"]
    end

    test "captures quality bonus application in calculated_weight_details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Quality Bonus Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      hq_list = Music::Albums::List.create!(
        name: "HQ List",
        status: :approved,
        high_quality_source: true
      )

      regular_list = Music::Albums::List.create!(
        name: "Regular List",
        status: :approved,
        high_quality_source: false
      )

      hq_ranked_list = RankedList.create!(list: hq_list, ranking_configuration: test_config)
      regular_ranked_list = RankedList.create!(list: regular_list, ranking_configuration: test_config)

      WeightCalculatorV1.new(hq_ranked_list).call
      WeightCalculatorV1.new(regular_ranked_list).call

      hq_bonus = hq_ranked_list.reload.calculated_weight_details["quality_bonus"]
      regular_bonus = regular_ranked_list.reload.calculated_weight_details["quality_bonus"]

      assert_equal true, hq_bonus["applied"]
      assert_equal false, regular_bonus["applied"]
      assert_equal 2.0 / 3.0, hq_bonus["reduction_factor"]
    end

    test "captures final calculation steps in calculated_weight_details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Final Calc Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 10
      )

      test_list = Music::Albums::List.create!(
        name: "Final Calc List",
        status: :approved
      )

      test_ranked_list = RankedList.create!(
        list: test_list,
        ranking_configuration: test_config
      )

      calculator = WeightCalculatorV1.new(test_ranked_list)
      weight = calculator.call

      final_calc = test_ranked_list.reload.calculated_weight_details["final_calculation"]

      assert_not_nil final_calc["total_penalty_percentage"]
      assert_not_nil final_calc["capped_penalty_percentage"]
      assert_not_nil final_calc["weight_after_penalty"]
      assert_not_nil final_calc["weight_after_floor"]
      assert_equal weight, final_calc["final_weight"]
    end

    test "captures voter count penalty details with calculation inputs" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Voter Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Voter Details List",
        status: :approved,
        number_of_voters: 1
      )

      voter_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Test Voter Penalty",
        dynamic_type: :number_of_voters
      )

      PenaltyApplication.create!(
        penalty: voter_penalty,
        ranking_configuration: test_config,
        value: 30
      )

      test_ranked_list = RankedList.create!(list: test_list, ranking_configuration: test_config)
      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details
      voter_penalties = details["penalties"].select { |p| p["source"] == "dynamic_voter_count" }

      assert voter_penalties.any?, "Should have voter count penalties (voter_count=1 always gets penalty)"
      penalty_detail = voter_penalties.first
      assert_equal "dynamic_voter_count", penalty_detail["source"]
      assert_not_nil penalty_detail["calculation"]
      assert_equal 1, penalty_detail["calculation"]["voter_count"]
      assert_not_nil penalty_detail["calculation"]["median_voter_count"]
      assert_not_nil penalty_detail["calculation"]["formula"]
    end

    test "captures attribute penalty details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Attribute Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Attribute Details List",
        status: :approved,
        category_specific: true
      )

      category_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Category Penalty",
        dynamic_type: :category_specific
      )

      PenaltyApplication.create!(
        penalty: category_penalty,
        ranking_configuration: test_config,
        value: 15
      )

      test_ranked_list = RankedList.create!(list: test_list, ranking_configuration: test_config)
      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details
      attribute_penalties = details["penalties"].select { |p| p["source"] == "dynamic_attribute" }

      assert_equal 1, attribute_penalties.size
      penalty_detail = attribute_penalties.first
      assert_equal "dynamic_attribute", penalty_detail["source"]
      assert_equal "category_specific", penalty_detail["dynamic_type"]
      assert_equal true, penalty_detail["attribute_value"]
      assert_equal 15, penalty_detail["value"]
    end

    test "applies penalty for creator_specific lists" do
      creator_specific_list = Books::List.create!(
        name: "Creator Specific List",
        status: :approved,
        creator_specific: true
      )

      creator_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Creator Specific Bias",
        dynamic_type: :creator_specific
      )

      PenaltyApplication.create!(
        penalty: creator_penalty,
        ranking_configuration: @books_config,
        value: 15
      )

      clean_list = Books::List.create!(
        name: "Clean List",
        status: :approved,
        creator_specific: false
      )

      creator_ranked = RankedList.create!(list: creator_specific_list, ranking_configuration: @books_config)
      clean_ranked = RankedList.create!(list: clean_list, ranking_configuration: @books_config)

      creator_weight = WeightCalculatorV1.new(creator_ranked).call
      clean_weight = WeightCalculatorV1.new(clean_ranked).call

      assert_operator clean_weight, :>, creator_weight
    end

    test "captures creator_specific penalty details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Creator Specific Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Creator Specific Details List",
        status: :approved,
        creator_specific: true
      )

      creator_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Creator Specific Penalty",
        dynamic_type: :creator_specific
      )

      PenaltyApplication.create!(
        penalty: creator_penalty,
        ranking_configuration: test_config,
        value: 15
      )

      test_ranked_list = RankedList.create!(list: test_list, ranking_configuration: test_config)
      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details
      attribute_penalties = details["penalties"].select { |p| p["source"] == "dynamic_attribute" && p["dynamic_type"] == "creator_specific" }

      assert_equal 1, attribute_penalties.size
      penalty_detail = attribute_penalties.first
      assert_equal "dynamic_attribute", penalty_detail["source"]
      assert_equal "creator_specific", penalty_detail["dynamic_type"]
      assert_equal true, penalty_detail["attribute_value"]
      assert_equal 15, penalty_detail["value"]
    end

    test "applies penalty for estimated voter count" do
      estimated_voters_list = Books::List.create!(
        name: "Estimated Voters List",
        status: :approved,
        voter_count_estimated: true
      )

      estimated_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Estimated Voter Count",
        dynamic_type: :voter_count_estimated
      )

      PenaltyApplication.create!(
        penalty: estimated_penalty,
        ranking_configuration: @books_config,
        value: 10
      )

      clean_list = Books::List.create!(
        name: "Clean List",
        status: :approved,
        voter_count_estimated: false
      )

      estimated_ranked = RankedList.create!(list: estimated_voters_list, ranking_configuration: @books_config)
      clean_ranked = RankedList.create!(list: clean_list, ranking_configuration: @books_config)

      estimated_weight = WeightCalculatorV1.new(estimated_ranked).call
      clean_weight = WeightCalculatorV1.new(clean_ranked).call

      assert_operator clean_weight, :>, estimated_weight
    end

    test "captures voter_count_estimated penalty details" do
      test_config = Music::Albums::RankingConfiguration.create!(
        name: "Estimated Voter Details Test #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      test_list = Music::Albums::List.create!(
        name: "Estimated Voter Details List",
        status: :approved,
        voter_count_estimated: true
      )

      estimated_penalty = Global::Penalty.create!(
        type: "Global::Penalty",
        name: "Estimated Voter Count Penalty",
        dynamic_type: :voter_count_estimated
      )

      PenaltyApplication.create!(
        penalty: estimated_penalty,
        ranking_configuration: test_config,
        value: 10
      )

      test_ranked_list = RankedList.create!(list: test_list, ranking_configuration: test_config)
      calculator = WeightCalculatorV1.new(test_ranked_list)
      calculator.call

      details = test_ranked_list.reload.calculated_weight_details
      attribute_penalties = details["penalties"].select { |p| p["source"] == "dynamic_attribute" && p["dynamic_type"] == "voter_count_estimated" }

      assert_equal 1, attribute_penalties.size
      penalty_detail = attribute_penalties.first
      assert_equal "dynamic_attribute", penalty_detail["source"]
      assert_equal "voter_count_estimated", penalty_detail["dynamic_type"]
      assert_equal true, penalty_detail["attribute_value"]
      assert_equal 10, penalty_detail["value"]
    end

    # --- western canon penalty -------------------------------------------------

    # Builds a books configuration carrying only the western-canon penalty, so the
    # calculated weight is 100 minus that penalty and nothing else.
    def western_canon_setup(percentage_western:, location_specific: false, apply_penalty: true)
      config = Books::RankingConfiguration.create!(
        name: "Western Canon Config #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )

      if apply_penalty
        penalty = Books::Penalty.create!(
          name: "Western Canon #{SecureRandom.hex(4)}",
          dynamic_type: :percentage_western
        )
        PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 10)
      end

      list = Books::List.create!(
        name: "Western Canon List #{SecureRandom.hex(4)}",
        status: :approved,
        location_specific: location_specific,
        high_quality_source: false
      )
      list.stubs(:percentage_western).returns(percentage_western)

      ranked_list = RankedList.create!(list: list, ranking_configuration: config)
      # The calculator memoises the list from the ranked_list, so hand it the
      # stubbed instance rather than letting it load a fresh one.
      ranked_list.stubs(:list).returns(list)

      WeightCalculatorV1.new(ranked_list)
    end

    test "penalises a list at or above the western canon threshold" do
      calculator = western_canon_setup(percentage_western: 94.68)

      assert_equal 90, calculator.call
    end

    test "records the actual percentage in the calculated weight details" do
      calculator = western_canon_setup(percentage_western: 94.68)
      calculator.call

      entry = calculator.ranked_list.reload.calculated_weight_details["penalties"]
        .find { |p| p["dynamic_type"] == "percentage_western" }

      assert_not_nil entry, "expected a percentage_western penalty entry"
      assert_equal "dynamic_attribute", entry["source"]
      assert_in_delta 94.68, entry["attribute_value"], 0.001
      assert_equal 10, entry["value"]
    end

    test "penalises a list exactly at the western canon threshold" do
      calculator = western_canon_setup(percentage_western: 90.0)

      assert_equal 90, calculator.call
    end

    test "does not penalise a list below the western canon threshold" do
      calculator = western_canon_setup(percentage_western: 89.99)

      assert_equal 100, calculator.call
    end

    test "exempts a location specific list from the western canon penalty" do
      calculator = western_canon_setup(percentage_western: 100.0, location_specific: true)

      assert_equal 100, calculator.call
    end

    test "does not penalise when the configuration has no western canon penalty" do
      calculator = western_canon_setup(percentage_western: 100.0, apply_penalty: false)

      assert_equal 100, calculator.call
    end

    test "does not penalise a list with no items" do
      calculator = western_canon_setup(percentage_western: nil)

      assert_equal 100, calculator.call
    end

    test "applies the configured penalty amount to a real books list" do
      config = ::Books::RankingConfiguration.create!(name: "WC E2E #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
      penalty = ::Books::Penalty.create!(name: "WC #{SecureRandom.hex(4)}", dynamic_type: :percentage_western)
      PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 25)

      list = ::Books::List.create!(name: "WC E2E List #{SecureRandom.hex(4)}", status: :approved, high_quality_source: false)
      ListItem.create!(list: list, listable: books_books(:war_and_peace), position: 1)
      ListItem.create!(list: list, listable: books_books(:got), position: 2)

      calculator = WeightCalculatorV1.new(RankedList.create!(list: list, ranking_configuration: config))

      assert_equal 75, calculator.call
      entry = calculator.ranked_list.reload.calculated_weight_details["penalties"].find { |p| p["dynamic_type"] == "percentage_western" }
      assert_in_delta 100.0, entry["attribute_value"], 0.001
      assert_equal 25, entry["value"]
    end

    test "does not penalise a non-books list even when the configuration carries a percentage_western penalty" do
      config = Music::Albums::RankingConfiguration.create!(name: "WC Music E2E #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
      penalty = Music::Penalty.create!(name: "WC Music #{SecureRandom.hex(4)}", dynamic_type: :percentage_western)
      PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 25)

      list = Music::Albums::List.create!(name: "WC Music E2E List #{SecureRandom.hex(4)}", status: :approved, high_quality_source: false)

      calculator = WeightCalculatorV1.new(RankedList.create!(list: list, ranking_configuration: config))

      assert_equal 100, calculator.call
    end

    # --- Books temporal coverage: log curve ---------------------------------

    def books_temporal_config(max_value)
      config = Books::RankingConfiguration.create!(
        name: "Books Temporal #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )
      penalty = Global::Penalty.create!(
        name: "Years covered #{SecureRandom.hex(4)}",
        dynamic_type: :num_years_covered
      )
      PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: max_value)
      config
    end

    def temporal_entry(ranked_list)
      ranked_list.reload.calculated_weight_details["penalties"].find { |p| p["source"] == "dynamic_temporal" }
    end

    test "books temporal penalty follows the log curve at the legacy bucket points" do
      config = books_temporal_config(50)
      one_decimal = {1 => 50.0, 5 => 34.8, 10 => 28.3, 25 => 19.6, 50 => 13.1, 75 => 9.3, 100 => 6.5}

      one_decimal.each do |years, expected|
        list = Books::List.create!(name: "Covers #{years} years", status: :approved, num_years_covered: years)
        ranked = RankedList.create!(list: list, ranking_configuration: config)
        WeightCalculatorV1.new(ranked).call

        entry = temporal_entry(ranked)
        exact = 50 * (1.0 - Math.log(years) / Math.log(WeightCalculatorV1::BOOKS_FULL_COVERAGE_YEARS))
        assert_in_delta expected, entry["value"], 0.05, "#{years} years (one decimal)"
        assert_in_delta exact, entry["value"], 1e-9, "#{years} years (exact)"
        assert_equal 200, entry["calculation"]["full_coverage_years"]
        assert_equal "Books::List", entry["calculation"]["media_type"]
        assert_equal (100 - exact).round, ranked.reload.weight, "#{years} years weight"
      end
    end

    test "books temporal penalty is zero at and beyond full coverage" do
      config = books_temporal_config(50)

      [200, 500].each do |years|
        list = Books::List.create!(name: "Covers #{years} years", status: :approved, num_years_covered: years)
        ranked = RankedList.create!(list: list, ranking_configuration: config)
        weight = WeightCalculatorV1.new(ranked).call

        assert_equal 100, weight, "#{years} years should carry no temporal penalty"
        assert_nil temporal_entry(ranked), "#{years} years should record no dynamic_temporal entry"
      end
    end

    test "books temporal penalty never exceeds the application value" do
      config = books_temporal_config(30)
      list = Books::List.create!(name: "Covers 1 year", status: :approved, num_years_covered: 1)
      ranked = RankedList.create!(list: list, ranking_configuration: config)
      WeightCalculatorV1.new(ranked).call

      assert_in_delta 30.0, temporal_entry(ranked)["value"], 1e-9
      assert_equal 70, ranked.reload.weight
    end

    # The extraction must be behaviour-preserving for every other domain: the
    # quadratic, its exponent and its details keys are exactly what they were.
    test "music temporal penalty keeps the quadratic curve and its details" do
      config = Music::Albums::RankingConfiguration.create!(
        name: "Music Temporal #{SecureRandom.hex(4)}",
        global: true,
        min_list_weight: 1
      )
      penalty = Global::Penalty.create!(name: "Years covered #{SecureRandom.hex(4)}", dynamic_type: :num_years_covered)
      PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 40)
      list = Music::Albums::List.create!(name: "Best of the 1990s", status: :approved, num_years_covered: 10)
      ranked = RankedList.create!(list: list, ranking_configuration: config)
      WeightCalculatorV1.new(ranked).call

      entry = temporal_entry(ranked)
      calc = entry["calculation"]
      assert_equal "max_value * ((1.0 - ratio) ** exponent)", calc["formula"]
      assert_equal 2.0, calc["exponent"]
      assert_equal "Music::Albums::List", calc["media_type"]
      assert_nil calc["full_coverage_years"]
      assert_in_delta 40 * ((1.0 - 10.0 / calc["max_year_range"])**2), entry["value"], 1e-9
      assert_equal (100 - entry["value"]).round, ranked.reload.weight
    end

    # --- crowd waiver ----------------------------------------------------------

    def crowd_ranked_list(voters:, names_unknown: true, estimated: true, names_value: 5, estimated_value: 5,
      list_class: Books::List, config_class: Books::RankingConfiguration, high_quality_source: false)
      config = config_class.create!(name: "Crowd #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
      {voter_names_unknown: names_value, voter_count_estimated: estimated_value}.each do |type, value|
        penalty = Global::Penalty.create!(name: "#{type} #{SecureRandom.hex(4)}", dynamic_type: type)
        PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: value)
      end
      list = list_class.create!(name: "Crowd #{SecureRandom.hex(4)}", status: :approved, number_of_voters: voters,
        voter_names_unknown: names_unknown, voter_count_estimated: estimated, high_quality_source: high_quality_source)
      RankedList.create!(list: list, ranking_configuration: config)
    end

    def waived_types(ranked_list)
      ranked_list.reload.calculated_weight_details["waived_penalties"].map { |entry| entry["dynamic_type"] }.sort
    end

    test "a books list above the crowd threshold pays neither unknown names nor estimated count" do
      ranked = crowd_ranked_list(voters: 1_001)

      assert_equal 100, WeightCalculatorV1.new(ranked).call
      details = ranked.reload.calculated_weight_details
      assert_empty details["penalties"].select { |p| %w[voter_names_unknown voter_count_estimated].include?(p["dynamic_type"]) }
      assert_equal %w[voter_count_estimated voter_names_unknown], waived_types(ranked)
      entry = details["waived_penalties"].first
      assert_equal [5, "crowd_voter_count", 1_001, 1_000], entry.values_at("would_have_cost", "reason", "voter_count", "threshold")
      assert entry["penalty_id"].present?
      assert_equal 0, details.dig("penalty_summary", "total_attribute_penalties")
    end

    test "waives each flag on its own" do
      names_only = crowd_ranked_list(voters: 750_000, estimated: false)
      count_only = crowd_ranked_list(voters: 750_000, names_unknown: false)

      assert_equal 100, WeightCalculatorV1.new(names_only).call
      assert_equal 100, WeightCalculatorV1.new(count_only).call
      assert_equal %w[voter_names_unknown], waived_types(names_only)
      assert_equal %w[voter_count_estimated], waived_types(count_only)
    end

    test "charges both at exactly the threshold and when the count is unknown" do
      [1_000, nil].each do |voters|
        ranked = crowd_ranked_list(voters: voters)

        assert_equal 90, WeightCalculatorV1.new(ranked).call, "voters #{voters.inspect}"
        assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"], "voters #{voters.inspect}"
      end
    end

    test "a fixed full-credit number does not stop the crowd waiver" do
      ranked = crowd_ranked_list(voters: 5_000)
      ranked.ranking_configuration.update!(voter_count_full_credit: 100)

      assert_equal 100, WeightCalculatorV1.new(ranked).call
      assert_equal %w[voter_count_estimated voter_names_unknown], waived_types(ranked)
    end

    test "records no waiver for a penalty that costs nothing on the configuration" do
      ranked = crowd_ranked_list(voters: 5_000, names_value: 0)

      assert_equal 100, WeightCalculatorV1.new(ranked).call
      assert_equal %w[voter_count_estimated], waived_types(ranked)
    end

    test "keeps charging music lists above the threshold" do
      ranked = crowd_ranked_list(voters: 5_000, list_class: Music::Albums::List, config_class: Music::Albums::RankingConfiguration)

      assert_equal 90, WeightCalculatorV1.new(ranked).call
      assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"]
    end

    test "the quality bonus sees only what is still charged" do
      ranked = crowd_ranked_list(voters: 5_000, high_quality_source: true)

      assert_equal 100, WeightCalculatorV1.new(ranked).call
      assert_equal 0, ranked.reload.calculated_weight_details.dig("quality_bonus", "penalty_before")
    end

    # --- single-voter location waiver ------------------------------------------

    # The configuration charges `voter_count_value` for one voter through the
    # voter-count curve (nil leaves the curve off it). With one list per
    # configuration, the median is that list's own count, so two voters cost
    # nothing on the curve.
    def single_voter_ranked_list(voters:, value: 5, voter_count_value: 10, list_class: Books::List,
      config_class: Books::RankingConfiguration, high_quality_source: false, other_value: nil)
      config = config_class.create!(name: "Single #{SecureRandom.hex(4)}", global: true, min_list_weight: 1)
      unless voter_count_value.nil?
        curve = Global::Penalty.create!(name: "Voter count #{SecureRandom.hex(4)}", dynamic_type: :number_of_voters)
        PenaltyApplication.create!(penalty: curve, ranking_configuration: config, value: voter_count_value)
      end
      # find_or_create: several tests call this twice, and id 8 can exist only once.
      location = Global::Penalty.find_or_create_by!(id: WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID) do |penalty|
        penalty.name = "Voters: are mostly from a single country/location"
      end
      PenaltyApplication.create!(penalty: location, ranking_configuration: config, value: value) unless value.nil?
      list = list_class.create!(name: "Single #{SecureRandom.hex(4)}", status: :approved,
        number_of_voters: voters, high_quality_source: high_quality_source)
      ListPenalty.create!(list: list, penalty: location)
      if other_value
        other = Global::Penalty.create!(name: "Other static #{SecureRandom.hex(4)}")
        PenaltyApplication.create!(penalty: other, ranking_configuration: config, value: other_value)
        ListPenalty.create!(list: list, penalty: other)
      end
      RankedList.create!(list: list, ranking_configuration: config)
    end

    def charged_ids(ranked_list)
      ranked_list.reload.calculated_weight_details["penalties"].map { |p| p["penalty_id"] }
    end

    test "a books list with one voter is not charged the single-country penalty" do
      ranked = single_voter_ranked_list(voters: 1, value: 20)

      assert_equal 90, WeightCalculatorV1.new(ranked).call
      details = ranked.reload.calculated_weight_details
      location_id = WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID
      refute_includes charged_ids(ranked), location_id
      assert_equal 1, details["waived_penalties"].size
      entry = details["waived_penalties"].first
      assert_equal ["static", 20, "single_voter", 1], entry.values_at("source", "would_have_cost", "reason", "voter_count")
      assert_equal location_id, entry["penalty_id"]
      assert entry["list_penalty_id"].present?
      assert_equal 0, details.dig("penalty_summary", "total_static_penalties")
    end

    test "charges the single-country penalty at two voters and when the count is unknown" do
      [2, nil].each do |voters|
        ranked = single_voter_ranked_list(voters: voters)

        assert_equal 95, WeightCalculatorV1.new(ranked).call, "voters #{voters.inspect}"
        assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"], "voters #{voters.inspect}"
      end
    end

    # The waiver rests on the voter-count curve already charging its maximum.
    # A configuration that does not charge it (a member can switch it off)
    # keeps charging 8.
    test "charges the single-country penalty when the configuration charges no voter count" do
      [0, nil].each do |voter_count_value|
        ranked = single_voter_ranked_list(voters: 1, voter_count_value: voter_count_value)

        assert_equal 95, WeightCalculatorV1.new(ranked).call, "voter count #{voter_count_value.inspect}"
        assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"], "voter count #{voter_count_value.inspect}"
        assert_includes charged_ids(ranked), WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID
      end
    end

    test "records no waiver when the single-country penalty costs nothing on the configuration" do
      [0, nil].each do |value|
        ranked = single_voter_ranked_list(voters: 1, value: value)

        assert_equal 90, WeightCalculatorV1.new(ranked).call, "value #{value.inspect}"
        assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"], "value #{value.inspect}"
      end
    end

    test "still charges other static penalties on a one-voter list" do
      ranked = single_voter_ranked_list(voters: 1, other_value: 10)

      assert_equal 80, WeightCalculatorV1.new(ranked).call
      refute_includes charged_ids(ranked), WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID
      assert_equal 1, ranked.calculated_weight_details["penalties"].count { |p| p["source"] == "static" }
      assert_equal 1, ranked.calculated_weight_details["waived_penalties"].size
    end

    test "keeps charging the single-country penalty on a one-voter music list" do
      ranked = single_voter_ranked_list(voters: 1, list_class: Music::Albums::List,
        config_class: Music::Albums::RankingConfiguration)

      assert_equal 85, WeightCalculatorV1.new(ranked).call
      assert_equal [], ranked.reload.calculated_weight_details["waived_penalties"]
    end

    test "the quality bonus does not see the waived single-country penalty" do
      ranked = single_voter_ranked_list(voters: 1, high_quality_source: true)

      WeightCalculatorV1.new(ranked).call
      assert_equal 10, ranked.reload.calculated_weight_details.dig("quality_bonus", "penalty_before")
    end

    # --- fixed voter-count full-credit number ----------------------------------

    # A clean music configuration (no fixture penalties) charging the voter-count curve at 85.
    def voter_curve_ranked_list(voters:, full_credit: nil, exponent: 1.5)
      config = Music::Albums::RankingConfiguration.create!(name: "Curve #{SecureRandom.hex(4)}", global: true,
        min_list_weight: 1, voter_count_full_credit: full_credit, voter_count_curve_exponent: exponent)
      penalty = Global::Penalty.create!(name: "Voter count #{SecureRandom.hex(4)}", dynamic_type: :number_of_voters)
      PenaltyApplication.create!(penalty: penalty, ranking_configuration: config, value: 85)
      list = Music::Albums::List.create!(name: "Curve #{SecureRandom.hex(4)}", status: :approved, number_of_voters: voters)
      RankedList.create!(list: list, ranking_configuration: config)
    end

    def voter_calculation(ranked_list)
      ranked_list.reload.calculated_weight_details["penalties"].find { |p| p["source"] == "dynamic_voter_count" }&.fetch("calculation")
    end

    test "a fixed full-credit number charges the log curve below it" do
      # 85 * (1 - ln(10)/ln(100))^1.5 = 30.05; 85 * (1 - ln(50)/ln(100))^1.5 = 4.96
      assert_equal 70, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 10, full_credit: 100)).call
      assert_equal 95, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 50, full_credit: 100)).call
    end

    test "a list at or above the full-credit number pays nothing" do
      [100, 101, 750_000].each do |voters|
        assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: voters, full_credit: 100)).call
      end
    end

    test "one voter or none pays the maximum on a fixed ranking" do
      [1, 0].each do |voters|
        assert_equal 15, WeightCalculatorV1.new(voter_curve_ranked_list(voters: voters, full_credit: 100)).call
      end

      ranked = voter_curve_ranked_list(voters: 1, full_credit: 100)
      WeightCalculatorV1.new(ranked).call
      calculation = voter_calculation(ranked)
      assert_equal 100, calculation["full_credit_voter_count"]
      assert_equal "max_value (voter_count <= 1)", calculation["formula"]
      assert_not calculation.key?("median_voter_count")
    end

    test "the exponent changes the fixed curve: higher is gentler" do
      # k = 2.0 at 10 voters: 85 * 0.25 = 21.25
      assert_equal 79, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 10, full_credit: 100, exponent: 2.0)).call
    end

    test "a full-credit number of 2 charges one voter the maximum and two voters nothing" do
      assert_equal 15, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 1, full_credit: 2)).call
      assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: 2, full_credit: 2)).call
    end

    test "a nil voter count pays nothing on a fixed ranking" do
      assert_equal 100, WeightCalculatorV1.new(voter_curve_ranked_list(voters: nil, full_credit: 100)).call
    end

    test "a fixed ranking never computes the median" do
      ranked = voter_curve_ranked_list(voters: 10, full_credit: 100)
      RankingConfiguration.any_instance.expects(:median_voter_count).never
      WeightCalculatorV1.new(ranked).call
    end

    test "fixed-mode details record the number, the exponent and the formula" do
      ranked = voter_curve_ranked_list(voters: 10, full_credit: 100)
      WeightCalculatorV1.new(ranked).call
      calc = voter_calculation(ranked)
      assert_equal 10, calc["voter_count"]
      assert_equal 100, calc["full_credit_voter_count"]
      assert_equal 1.5, calc["exponent"]
      assert_in_delta 0.5, calc["log_ratio"], 0.0001
      assert_equal "max_value * ((1.0 - ln(voter_count) / ln(full_credit_voter_count)) ** exponent)", calc["formula"]
      assert_not calc.key?("median_voter_count")
    end

    test "the exponent is ignored while no full-credit number is set" do
      ranked = voter_curve_ranked_list(voters: 10, full_credit: nil, exponent: 9.0)
      other = Music::Albums::List.create!(name: "Big #{SecureRandom.hex(4)}", status: :approved, number_of_voters: 40)
      RankedList.create!(list: other, ranking_configuration: ranked.ranking_configuration)
      # median of [10, 40] = 25.0; 85 * (1 - 10/25)^2 = 30.6
      assert_equal 69, WeightCalculatorV1.new(ranked).call
      calc = voter_calculation(ranked)
      assert_equal 25.0, calc["median_voter_count"]
      assert_equal 2.0, calc["exponent"]
    end

    test "clearing the full-credit number returns the median rule's weight and details" do
      ranked = voter_curve_ranked_list(voters: 10)
      other = Music::Albums::List.create!(name: "Big #{SecureRandom.hex(4)}", status: :approved, number_of_voters: 40)
      RankedList.create!(list: other, ranking_configuration: ranked.ranking_configuration)
      before_weight = WeightCalculatorV1.new(ranked).call
      before_calc = voter_calculation(ranked)

      ranked.ranking_configuration.update!(voter_count_full_credit: 100)
      assert_equal 70, WeightCalculatorV1.new(ranked.reload).call

      ranked.ranking_configuration.update!(voter_count_full_credit: nil)
      assert_equal before_weight, WeightCalculatorV1.new(ranked.reload).call
      assert_equal before_calc, voter_calculation(ranked)
    end

    test "the one-voter waiver still applies on a fixed books ranking" do
      ranked = single_voter_ranked_list(voters: 1)
      ranked.ranking_configuration.update!(voter_count_full_credit: 100)
      WeightCalculatorV1.new(ranked.reload).call
      assert_equal ["single_voter"], ranked.reload.calculated_weight_details["waived_penalties"].map { |w| w["reason"] }
    end
  end
end
