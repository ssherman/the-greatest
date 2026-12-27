require "test_helper"

module Rankings
  class ScoreCurveComponentTest < ViewComponent::TestCase
    setup do
      @curve = Services::RankingConfiguration::ExplainerData::ScoreCurve.new(
        list_length: 50,
        top_score: 123.1,
        middle_score: 103.2,
        bottom_score: 100.0,
        ratio: 1.23
      )
    end

    def render_curve(media_nouns: "books", fixed: true, length: 35)
      rule = ::RankingConfiguration::ListLengthRule.new(fixed: fixed, length: length)
      render_inline(ScoreCurveComponent.new(curve: @curve, media_nouns: media_nouns, list_length_rule: rule))
    end

    test "renders the top and bottom scores" do
      render_curve(media_nouns: "books")

      assert_text "123.1"
      assert_text "100.0"
    end

    test "states the ratio" do
      render_curve(media_nouns: "books")

      assert_text "1.23"
    end

    test "uses the media noun in the copy" do
      render_curve(media_nouns: "albums and songs")

      assert_text(/albums and songs/)
    end

    test "names the configuration's own media noun in the sentence introducing the table" do
      render_curve(media_nouns: "albums")

      assert_text "This is computed from the albums configuration."
    end

    test "explains a fixed typical list length" do
      render_curve(fixed: true, length: 35)

      assert_text "The size of that bonus also depends on the typical list length, which we have set to 35", normalize_ws: true
      assert_text "adding new lists does not change", normalize_ws: true
    end

    test "explains a median typical list length, naming whose lists it measures" do
      render_curve(media_nouns: "albums", fixed: false, length: 100)

      assert_text "The size of that bonus also depends on the typical list length, which is the median length of all our lists of albums, currently 100", normalize_ws: true
      assert_no_text "we have set", normalize_ws: true
    end
  end
end
