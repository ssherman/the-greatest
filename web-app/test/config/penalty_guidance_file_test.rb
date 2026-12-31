require "test_helper"

# The real guidance.yml, not a stub: penalties:load_guidance reads it in
# production, and a YAML syntax error there loads none of the guidance.
class PenaltyGuidanceFileTest < ActiveSupport::TestCase
  CONSOLIDATED_AWAY = [21, 27, 31, 32, 36, 37, 38, 39, 42].freeze

  setup do
    @entries = YAML.load_file(Rails.root.join("config/penalties/guidance.yml"))
  end

  test "parses to a list of entries with an integer id, a name and guidance" do
    assert_kind_of Array, @entries
    assert @entries.all? { |entry| entry.is_a?(Hash) }
    assert @entries.all? { |entry| entry["id"].is_a?(Integer) }
    assert @entries.all? { |entry| entry["name"].to_s.strip.present? && entry["guidance"].to_s.strip.present? }
  end

  test "ids are unique" do
    ids = @entries.map { |entry| entry["id"] }
    assert_equal ids.uniq, ids
  end

  test "carries the voter, location and mixed-voter penalties and none of the consolidated ones" do
    ids = @entries.map { |entry| entry["id"] }
    assert_empty [13, 14, 15, 18, 44, 46] - ids
    assert_empty CONSOLIDATED_AWAY & ids
  end

  test "penalty 3 distinguishes a closed influence ballot from an ordinary favourites shortlist" do
    guidance = @entries.find { |entry| entry["id"] == 3 }.fetch("guidance")

    assert_match(/closed ballot.*nominations.*apply 3.*results.*favourites/i, guidance)
    assert_match(/influence on their own writing/i, guidance)
    assert_match(/shortlist alone.*insufficient/i, guidance)
  end

  test "penalty 50 covers a publication-market requirement, and 6 and 15 point to it" do
    by_id = @entries.index_by { |entry| entry["id"] }

    assert_equal "List: only covers books published in 1 specific country/language market", by_id[50]["name"]
    assert_includes by_id[15]["guidance"], "penalty 50"
    assert_includes by_id[6]["guidance"], "penalty 50"
    refute_includes by_id[15]["guidance"], "is not a limit by place: books from anywhere qualified"
    refute_includes by_id[6]["guidance"], "is not a language limit and does not take this"
  end

  test "penalty 50 stays off a translated-books list, a same-origin market and a first-publication rule" do
    guidance = @entries.find { |entry| entry["id"] == 50 }["guidance"]

    assert_includes guidance, "takes 43 only"
    assert_includes guidance, "only when the market differs from the origin"
    assert_includes guidance, "\"First published in\""
  end

  test "12 and 18 say they cost nothing on books above 1,000 voters, and the flag is still set" do
    by_id = @entries.index_by { |entry| entry["id"] }

    [12, 18].each do |id|
      assert_includes by_id[id]["guidance"], "is above 1,000", "penalty #{id}"
      assert_includes by_id[id]["guidance"], "Still set it when it is true.", "penalty #{id}"
    end
  end

  test "8 says it costs nothing on books at one voter, and is still attached" do
    guidance = @entries.find { |entry| entry["id"] == 8 }["guidance"]

    assert_includes guidance, "when `number_of_voters` is 1"
    assert_includes guidance, "Still attach it when it is true"
  end

  test "13 and 18 count one edition's panel on a list gathered across years, and call it confirmed" do
    by_id = @entries.index_by { |entry| entry["id"] }

    assert_includes by_id[13]["guidance"], "the count is one edition's panel"
    assert_includes by_id[13]["guidance"], "never the different people who served across all of them"
    assert_includes by_id[13]["guidance"], "count that body's voting members"
    assert_includes by_id[18]["guidance"], "the average size of one edition's panel is confirmed, not estimated"
    assert_includes by_id[18]["guidance"], "set this only when the source never says how many people chose"
    [13, 18].each do |id|
      assert_includes by_id[id]["guidance"], "even though panels vary from year to year", "penalty #{id}"
    end
  end

  test "13 replaces a recorded count that adds people across editions with one edition's panel" do
    guidance = @entries.find { |entry| entry["id"] == 13 }["guidance"]

    assert_includes guidance, "A recorded count that adds people across editions, or counts a jury that only shortlists, is contradicted by the source: replace it with one edition's panel."
  end

  test "10 charges panels of people who are not book people, 44 the mixed ones, and 11 names no staff as experts" do
    by_id = @entries.index_by { |entry| entry["id"] }

    ten = by_id[10]["guidance"]
    ["celebrities", "public figures", "visual artists", "general staff outside its books coverage",
      "librarians", "booksellers", "books desk"].each do |phrase|
      assert_includes ten, phrase
    end
    assert_includes ten, "use 44"

    forty_four = by_id[44]["guidance"]
    assert_includes forty_four, "book people"
    assert_includes forty_four, "the public voted from a shortlist"

    eleven = by_id[11]["guidance"]
    assert_includes eleven, "never takes this"
    refute_includes eleven, "one publication's staff) never takes this: experts choosing books"
  end

  test "10 takes a panel that is half or more not book people, 44 a third to half, and neither below a third" do
    by_id = @entries.index_by { |entry| entry["id"] }

    ten = by_id[10]["guidance"]
    assert_includes ten, "Half or more of the panel are not book people: attach this."
    assert_includes ten, "From about a third up to half not book people, or the public ranking a shortlist that book people chose: use 44 instead."
    assert_includes ten, "Fewer than about a third not book people: neither."
    refute_includes ten, "Mostly not book people: attach this."

    forty_four = by_id[44]["guidance"]
    assert_includes forty_four, "from about a third up to half of the panel were not book people"
    assert_includes forty_four, "If half or more of the panel were not book people"
  end

  test "10 does not count a memoir or a non-book critic as a book person, overrides a narrower description, and 44 takes only a book people's shortlist" do
    by_id = @entries.index_by { |entry| entry["id"] }

    ten = by_id[10]["guidance"]
    assert_includes ten, "book critics"
    assert_includes ten, "a public figure who has also published a memoir is still a public figure"
    assert_includes ten, "on books this guidance decides"

    forty_four = by_id[44]["guidance"]
    assert_includes forty_four, "the public voted from a shortlist that book people chose"
    refute_includes forty_four, "critics, editors or experts chose"
  end

  test "14 also covers a list no person chose, computed from holdings, sales or loans, and leaves the count null" do
    guidance = @entries.find { |entry| entry["id"] == 14 }["guidance"]

    assert_includes guidance, "a list that no person chose"
    assert_includes guidance, "library holdings, sales or loans"
    assert_includes guidance, "not a vote or a rating"
    assert_includes guidance, "leave `number_of_voters` null"
  end

  test "17 infers a span when the source limits the whole list to modern or recent books without dates" do
    guidance = @entries.find { |entry| entry["id"] == 17 }["guidance"]

    [
      "Dates or a period the source gives always win",
      "limits the whole list",
      "50 for modern or contemporary books, modern classics, or books by contemporary or living authors",
      "25 for recent or new books",
      "the list's `year_published` minus the year that book was first published in any language, plus 1",
      "Never go below the 50 or 25",
      "a mix (\"classic and modern\"",
      "the Modern Library", "chosen by fifty contemporary writers", "modernist novels",
      "not our translated title",
      "say in the note that the span was inferred",
      "Keep a span already recorded unless the source contradicts it",
      "Leave it null for an all-time list and for a list with a `covered_year`"
    ].each { |phrase| assert_includes guidance, phrase }
  end
end
