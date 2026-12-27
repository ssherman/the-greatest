require "test_helper"

module Rankings
  class ConfigurationFactsComponentTest < ViewComponent::TestCase
    setup do
      @configuration = ranking_configurations(:books_global)
    end

    def render_component(configurations:, list_length_rules: nil, voter_count_rules: nil)
      render_inline(ConfigurationFactsComponent.new(
        configurations: configurations,
        list_length_rules: list_length_rules || configurations.index_with { RankingConfiguration::ListLengthRule.new(fixed: false, length: 50) },
        voter_count_rules: voter_count_rules || configurations.index_with { RankingConfiguration::VoterCountRule.new(fixed: false, full_credit: 24, exponent: nil) }
      ))
    end

    test "renders the configuration name" do
      render_component(configurations: [@configuration])

      assert_text @configuration.name
    end

    test "renders the exponent and bonus pool, each in its own row" do
      @configuration.update!(exponent: 3.0, bonus_pool_percentage: 4.0)

      render_component(configurations: [@configuration])

      exponent_row = page.find("tr", text: "Position bonus curve")
      assert_text(exponent_row, "3.0")

      bonus_pool_row = page.find("tr", text: "Bonus pool")
      assert_text(bonus_pool_row, "4.0")
    end

    test "reports the weight floor as zero rather than the stored minimum when the minimum is negative" do
      @configuration.update!(min_list_weight: -50)

      render_component(configurations: [@configuration])

      assert_no_text "-50"
      floor_row = page.find("tr", text: "Lowest possible weight")
      assert_text(floor_row, "0")
    end

    test "reports the weight floor as the stored minimum when it is positive" do
      # Music and games configurations carry min_list_weight: 1, and that
      # floor IS reachable (a fully-penalised list floors at 1, not 0) --
      # unlike books' inert -50, this one must be shown, not zeroed out.
      music_config = ranking_configurations(:music_albums_global)
      music_config.update!(min_list_weight: 1)

      render_component(configurations: [music_config])

      floor_row = page.find("tr", text: "Lowest possible weight")
      assert_text(floor_row, "1")
    end

    test "labels each typical list length as set by us or as a median" do
      books = ranking_configurations(:books_global)
      albums = ranking_configurations(:music_albums_global)

      rule = RankingConfiguration::ListLengthRule

      render_component(configurations: [books, albums], list_length_rules: {
        books => rule.new(fixed: true, length: 35),
        albums => rule.new(fixed: false, length: 275.5)
      })

      length_row = page.find("tr", text: "Typical list length")
      assert_text(length_row, "35 (set by us)")
      assert_text(length_row, "275.5 (median of all lists)")
    end

    test "shows the fixed full-credit number, or the median labelled as one, without querying" do
      books = ranking_configurations(:books_global)
      albums = ranking_configurations(:music_albums_global)
      [books, albums].each { |c|
        c.expects(:median_voter_count).never
        c.expects(:voter_count_rule).never
      }
      rule = RankingConfiguration::VoterCountRule

      render_component(configurations: [books, albums], voter_count_rules: {
        books => rule.new(fixed: true, full_credit: 100, exponent: 1.5),
        albums => rule.new(fixed: false, full_credit: 20.0, exponent: nil)
      })

      row = page.find("tr", text: "Voters needed for full credit")
      assert_text(row, "100")
      assert_text(row, "20.0 (median of its lists)")
      assert_no_text "Typical voters per list"
    end

    test "formats a large median with a delimiter" do
      render_component(configurations: [@configuration], voter_count_rules: {
        @configuration => RankingConfiguration::VoterCountRule.new(fixed: false, full_credit: 1500, exponent: nil)
      })
      assert_text(page.find("tr", text: "Voters needed for full credit"), "1,500 (median of its lists)")
    end

    test "shows not recorded when a median ranking has no counted lists" do
      render_component(configurations: [@configuration], voter_count_rules: {
        @configuration => RankingConfiguration::VoterCountRule.new(fixed: false, full_credit: nil, exponent: nil)
      })
      assert_text(page.find("tr", text: "Voters needed for full credit"), "not recorded")
    end
  end
end
