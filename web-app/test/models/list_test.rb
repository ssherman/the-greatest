# == Schema Information
#
# Table name: lists
#
#  id                    :bigint           not null, primary key
#  activate_after_audit  :boolean          default(FALSE), not null
#  activated_at          :datetime
#  auto_generated_kind   :integer
#  auto_generated_year   :integer
#  category_specific     :boolean
#  claims                :integer          default(0), not null
#  covered_year          :integer
#  creator_specific      :boolean
#  description           :text
#  estimated_quality     :integer          default(0), not null
#  high_quality_source   :boolean
#  items_json            :jsonb
#  items_need_revision   :boolean          default(FALSE), not null
#  lease_expires_at      :datetime
#  lease_token           :string
#  location_specific     :boolean
#  name                  :string           not null
#  needs_human_at        :datetime
#  num_years_covered     :integer
#  number_of_voters      :integer
#  raw_content           :text
#  simplified_content    :text
#  source                :string
#  source_country_origin :string
#  status                :integer          default("unapproved"), not null
#  submitted_at          :datetime
#  submitter_email       :string
#  submitter_ip          :string
#  type                  :string           not null
#  url                   :string
#  voter_count_estimated :boolean
#  voter_count_unknown   :boolean
#  voter_details         :text
#  voter_names_unknown   :boolean
#  wizard_state          :jsonb
#  year_published        :integer
#  yearly_award          :boolean
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  claimed_by_id         :bigint
#  musicbrainz_series_id :string
#  submitted_by_id       :bigint
#
# Indexes
#
#  index_lists_on_activated_at                           (activated_at)
#  index_lists_on_claimed_by_id                          (claimed_by_id)
#  index_lists_on_covered_year                           (covered_year)
#  index_lists_on_submitted_at                           (submitted_at)
#  index_lists_on_submitted_by_id                        (submitted_by_id)
#  index_lists_on_type_and_auto_generated_kind_and_year  (type,auto_generated_kind,auto_generated_year) UNIQUE NULLS NOT DISTINCT WHERE (auto_generated_kind IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (claimed_by_id => users.id)
#  fk_rails_...  (submitted_by_id => users.id)
#
require "test_helper"

class ListTest < ActiveSupport::TestCase
  test "should be valid with valid attributes" do
    assert lists(:basic_list).valid?
  end

  test "should require name" do
    list = lists(:basic_list)
    list.name = nil
    assert_not list.valid?
    assert_includes list.errors[:name], "can't be blank"
  end

  test "should require type" do
    list = lists(:basic_list)
    list.type = nil
    assert_not list.valid?
    assert_includes list.errors[:type], "can't be blank"
  end

  test "should require status" do
    list = lists(:basic_list)
    list.status = nil
    assert_not list.valid?
    assert_includes list.errors[:status], "can't be blank"
  end

  test "should accept valid URL format" do
    list = lists(:basic_list)
    list.url = "https://example.com/list"
    assert list.valid?
  end

  test "should reject invalid URL format" do
    list = lists(:basic_list)
    list.url = "not-a-url"
    assert_not list.valid?
    assert_includes list.errors[:url], "must be an http or https url"
  end

  test "should accept blank URL" do
    list = lists(:basic_list)
    list.url = ""
    assert list.valid?
  end

  test "rejects a javascript scheme url" do
    list = lists(:basic_list)
    list.url = "javascript:alert(1)"

    assert_not list.valid?
    assert_includes list.errors[:url], "must be an http or https url"
  end

  test "rejects a data scheme url" do
    list = lists(:basic_list)
    list.url = "data:text/html,<script>alert(1)</script>"

    assert_not list.valid?
  end

  test "accepts http and https urls" do
    list = lists(:basic_list)

    list.url = "http://example.com/list"
    assert list.valid?

    list.url = "https://example.com/list"
    assert list.valid?
  end

  test "should have correct enum values" do
    assert_equal 0, List.statuses[:unapproved]
    assert_equal 1, List.statuses[:approved]
    assert_equal 2, List.statuses[:rejected]
  end

  test "approved scope should return approved lists" do
    approved_lists = List.approved
    assert_includes approved_lists, lists(:approved_list)
    assert_includes approved_lists, lists(:high_quality_list)
    assert_not_includes approved_lists, lists(:basic_list)
  end

  test "high_quality scope should return high quality lists" do
    high_quality_lists = List.high_quality
    assert_includes high_quality_lists, lists(:high_quality_list)
    assert_includes high_quality_lists, lists(:approved_list)
    assert_not_includes high_quality_lists, lists(:basic_list)
  end

  test "by_year scope should return lists by year" do
    lists_2023 = List.by_year(2023)
    assert_includes lists_2023, lists(:yearly_award_list)
  end

  test "yearly_awards scope should return yearly award lists" do
    award_lists = List.yearly_awards
    assert_includes award_lists, lists(:yearly_award_list)
    assert_not_includes award_lists, lists(:basic_list)
  end

  test "search_by_name scope should find lists with matching name (case-insensitive)" do
    results = List.search_by_name("basic")
    assert_includes results, lists(:basic_list)

    # Case insensitive
    results_upper = List.search_by_name("BASIC")
    assert_includes results_upper, lists(:basic_list)
  end

  test "search_by_name scope should find lists with matching source (case-insensitive)" do
    list = Music::Songs::List.create!(name: "Test List", source: "Rolling Stone Magazine", status: :unapproved)

    results = List.search_by_name("rolling")
    assert_includes results, list

    # Case insensitive
    results_upper = List.search_by_name("ROLLING")
    assert_includes results_upper, list

    list.destroy
  end

  test "search_by_name scope should return all lists when query is blank" do
    assert_equal List.count, List.search_by_name("").count
    assert_equal List.count, List.search_by_name(nil).count
    assert_equal List.count, List.search_by_name("   ").count
  end

  test "search_by_name scope should escape special SQL characters" do
    # Create a list with special characters in the name
    list = Music::Songs::List.create!(name: "100% Best Songs", status: :unapproved)

    # Should find it with exact special char search
    results = List.search_by_name("100%")
    assert_includes results, list

    # % should not act as wildcard
    results = List.search_by_name("%")
    assert results.all? { |l| l.name.include?("%") || l.source&.include?("%") }

    list.destroy
  end

  test "STI should work with domain-specific classes" do
    books_list = lists(:books_list)
    movies_list = lists(:movies_list)
    music_albums_list = lists(:music_albums_list)
    music_songs_list = lists(:music_songs_list)
    games_list = lists(:games_list)

    assert_equal "Books::List", books_list.type
    assert_equal "Movies::List", movies_list.type
    assert_equal "Music::Albums::List", music_albums_list.type
    assert_equal "Music::Songs::List", music_songs_list.type
    assert_equal "Games::List", games_list.type

    assert books_list.is_a?(Books::List)
    assert movies_list.is_a?(Movies::List)
    assert music_albums_list.is_a?(Music::Albums::List)
    assert music_songs_list.is_a?(Music::Songs::List)
    assert games_list.is_a?(Games::List)
  end

  test "destroying list should destroy associated list_items" do
    list = lists(:basic_list)
    item_count = list.list_items.count
    assert item_count > 0

    list.destroy
    assert_equal 0, ListItem.where(list: list).count
  end

  # Test parse_with_ai! method
  test "parse_with_ai! should call ImportService" do
    list = lists(:basic_list)
    Services::Lists::ImportService.expects(:call).with(list).returns({success: true, data: {}})

    result = list.parse_with_ai!

    assert_equal({success: true, data: {}}, result)
  end

  # Test automatic content simplification callback
  test "should automatically simplify content when raw_content is present on save" do
    list = lists(:basic_list)
    raw_content = "<div><script>alert('test')</script><p>Content</p></div>"
    simplified = "<div><p>Content</p></div>"

    Services::Html::SimplifierService.expects(:call).with(raw_content).returns(simplified)

    list.raw_content = raw_content
    list.save!

    assert_equal simplified, list.simplified_content
  end

  # ============================================
  # Wizard Manager Delegation Test
  # ============================================

  test "wizard_manager returns StateManager for list" do
    list = lists(:music_songs_list)
    manager = list.wizard_manager

    assert_instance_of Services::Lists::Wizard::Music::Songs::StateManager, manager
    assert_equal list, manager.list
  end

  test "wizard_manager is memoized" do
    list = lists(:music_songs_list)
    manager1 = list.wizard_manager
    manager2 = list.wizard_manager

    assert_same manager1, manager2
  end

  test "stamps activated_at when a list becomes active" do
    list = lists(:basic_list)
    assert_nil list.activated_at

    list.update!(status: :active)

    assert_not_nil list.reload.activated_at
  end

  test "a hand status change away from unapproved clears activate_after_audit" do
    %i[approved active rejected].each do |status|
      list = lists(:basic_list)
      list.update_columns(status: ::List.statuses[:unapproved], activate_after_audit: true)
      list.update!(status: status)
      refute list.reload.activate_after_audit, status.to_s
    end
  end

  test "a marked list saved while still unapproved keeps activate_after_audit" do
    list = lists(:basic_list)
    list.update_columns(status: ::List.statuses[:unapproved], activate_after_audit: true)
    list.update!(name: "Renamed")
    assert list.reload.activate_after_audit
  end

  test "does not stamp activated_at when a list changes to a non-active status" do
    list = lists(:basic_list)

    list.update!(status: :approved)

    assert_nil list.reload.activated_at
  end

  test "does not restamp activated_at when saving an already-active list" do
    list = lists(:basic_list)
    list.update!(status: :active)
    original = list.reload.activated_at

    travel 1.hour do
      list.update!(name: "Renamed List")
    end

    assert_equal original, list.reload.activated_at
  end

  test "stamps activated_at when a list is created with status active" do
    list = Music::Songs::List.create!(name: "Freshly Active List", status: :active)

    assert_not_nil list.activated_at
  ensure
    list&.destroy
  end

  test "does not stamp activated_at when a list is created at the default status" do
    list = Music::Songs::List.new(name: "Freshly Unapproved List")
    assert_not list.status_changed?

    list.save!

    assert_nil list.activated_at
  ensure
    list&.destroy
  end

  test "restamps activated_at when a list is reactivated" do
    list = lists(:basic_list)
    list.update!(status: :active)
    first = list.reload.activated_at
    list.update!(status: :unapproved)

    travel 1.hour do
      list.update!(status: :active)
    end

    assert list.reload.activated_at > first
  end

  test "search_text matches on name case-insensitively" do
    assert_includes List.search_text("basic"), lists(:basic_list)
    assert_includes List.search_text("BASIC"), lists(:basic_list)
  end

  test "search_text matches on source" do
    assert_includes List.search_text("Test Source"), lists(:basic_list)
  end

  test "search_text matches on url" do
    assert_includes List.search_text("example.com"), lists(:basic_list)
  end

  test "search_text returns all lists when the query is blank" do
    assert_equal List.count, List.search_text("").count
    assert_equal List.count, List.search_text(nil).count
    assert_equal List.count, List.search_text("   ").count
  end

  test "search_text escapes SQL LIKE wildcards" do
    list = Music::Songs::List.create!(name: "Top_100 Songs", status: :unapproved)

    results = List.search_text("_")

    assert_includes results, list
    assert_not_includes results, lists(:basic_list)
  ensure
    list&.destroy
  end

  test "percentage_western is nil for media that carry no country data" do
    assert_nil lists(:movies_list).percentage_western
  end

  test "auto_generated? reflects the kind column" do
    list = lists(:basic_list)

    refute list.auto_generated?

    list.update!(auto_generated_kind: :user_favorites)

    assert list.auto_generated?
    assert list.generated_user_favorites?
  end

  test "destroying a list destroys its ranked_lists rows" do
    list = lists(:basic_list)
    config = ranking_configurations(:books_global)
    ranked_list = RankedList.create!(list: list, ranking_configuration: config, weight: 10)

    list.destroy!

    refute RankedList.exists?(ranked_list.id)
  end

  test "destroying a normal list with items succeeds" do
    list = lists(:basic_list)
    item = ListItem.create!(list: list, listable: books_books(:war_and_peace), position: 1)

    list.destroy!

    refute List.exists?(list.id)
    refute ListItem.exists?(item.id)
  end

  test "refuses to destroy an auto-generated list" do
    list = lists(:basic_list)
    list.update!(auto_generated_kind: :user_favorites)

    error = assert_raises(List::AutoGeneratedListError) { list.destroy }

    assert_includes error.message, "managed by the generator"
    assert List.exists?(list.id)
  end

  test "refuses to destroy an auto-generated list through destroy!" do
    list = lists(:basic_list)
    list.update!(auto_generated_kind: :user_favorites)

    assert_raises(List::AutoGeneratedListError) { list.destroy! }
    assert List.exists?(list.id)
  end

  test "refuses a scoped destroy_all that would take an auto-generated list" do
    list = lists(:basic_list)
    list.update!(auto_generated_kind: :user_favorites)

    assert_raises(List::AutoGeneratedListError) do
      List.where(id: list.id).destroy_all
    end
    assert List.exists?(list.id)
  end

  test "carries the public submission fields" do
    list = lists(:basic_list)
    list.update!(
      submitted_at: Time.current,
      submitter_email: "reader@example.com",
      submitter_ip: "203.0.113.7"
    )

    list.reload
    assert_not_nil list.submitted_at
    assert_equal "reader@example.com", list.submitter_email
    assert_equal "203.0.113.7", list.submitter_ip
  end

  test "submission fields default to nil for an admin-created list" do
    list = Books::List.create!(name: "Admin made", status: :unapproved)

    assert_nil list.submitted_at
    assert_nil list.submitter_email
    assert_nil list.submitter_ip
  end

  test "simplifies raw content on save by default" do
    list = Books::List.create!(
      name: "Simplify me", status: :unapproved,
      raw_content: "<ul><li>One</li><li>Two</li></ul>"
    )

    assert_not_nil list.simplified_content
  end

  test "skips simplification when skip_content_simplification is set" do
    list = Books::List.new(
      name: "Skip me", status: :unapproved,
      raw_content: "<ul><li>One</li><li>Two</li></ul>"
    )
    list.skip_content_simplification = true
    list.save!

    assert_nil list.simplified_content
  end

  # ActiveModel raises RangeError when SERIALIZING an out-of-range integer, not
  # when casting it -- so without these validations `valid?` returns true and
  # `save` then raises an unhandled exception. On the public submission endpoint
  # that is a 500 any client can trigger with a crafted POST.
  test "rejects integers above the postgres 4-byte column range" do
    %i[year_published number_of_voters num_years_covered].each do |field|
      list = Books::List.new(:name => "Too big", :status => :unapproved, field => 99_999_999_999)

      assert_not list.valid?, "#{field} should reject a value above 2^31-1"
      assert_includes list.errors.attribute_names, field
    end
  end

  test "rejects integers below the postgres 4-byte column range" do
    list = Books::List.new(name: "Too small", status: :unapproved, year_published: -99_999_999_999)

    assert_not list.valid?
    assert_includes list.errors.attribute_names, :year_published
  end

  test "still accepts ordinary integer values" do
    list = Books::List.new(
      name: "Ordinary", status: :unapproved,
      year_published: 2024, number_of_voters: 500, num_years_covered: 50
    )

    assert list.valid?, list.errors.full_messages.to_sentence
  end

  test "auto_generated_kind carries the two year rollup values" do
    list = Books::List.new(name: "x", auto_generated_kind: :year_top, auto_generated_year: 2025)
    assert list.generated_year_top?
    assert list.auto_generated?

    list.auto_generated_kind = :year_honorable_mention
    assert list.generated_year_honorable_mention?
  end

  test "one generated list of each kind per type per year" do
    Books::List.create!(name: "Top 2025", status: :active,
      auto_generated_kind: :year_top, auto_generated_year: 2025)

    assert_raises(ActiveRecord::RecordNotUnique) do
      Books::List.create!(name: "Dupe", status: :active,
        auto_generated_kind: :year_top, auto_generated_year: 2025)
    end
  end

  test "different years of the same kind coexist" do
    Books::List.create!(name: "Top 2025", status: :active,
      auto_generated_kind: :year_top, auto_generated_year: 2025)
    other = Books::List.create!(name: "Top 2024", status: :active,
      auto_generated_kind: :year_top, auto_generated_year: 2024)

    assert other.persisted?
  end

  test "user_favorites still collapses to one per type despite a null year" do
    Books::List.create!(name: "Favs", status: :active, auto_generated_kind: :user_favorites)

    assert_raises(ActiveRecord::RecordNotUnique) do
      Books::List.create!(name: "Dupe favs", status: :active, auto_generated_kind: :user_favorites)
    end
  end

  test "voter_details is capped at 20,000 characters" do
    list = Books::List.new(name: "Panel", status: :active, voter_details: "a" * 20_000)
    assert list.valid?

    list.voter_details = "a" * 20_001
    refute list.valid?
    assert list.errors[:voter_details].any?
  end

  test "voter_details normalizes blank to nil and strips" do
    assert_nil Books::List.new(name: "P", voter_details: "  \n ").voter_details
    assert_equal "Jane", Books::List.new(name: "P", voter_details: " Jane \n").voter_details
  end

  test "name_with_source appends source and year when present" do
    list = Books::List.new(name: "Guardian 100", source: "The Guardian", year_published: 2003)
    assert_equal "Guardian 100 (The Guardian, 2003)", list.name_with_source

    assert_equal "Guardian 100 (The Guardian)", Books::List.new(name: "Guardian 100", source: "The Guardian").name_with_source
    assert_equal "Guardian 100 (2003)", Books::List.new(name: "Guardian 100", year_published: 2003).name_with_source
    assert_equal "Guardian 100", Books::List.new(name: "Guardian 100").name_with_source
  end

  test "needing_a_person holds only unapproved lists handed to a person" do
    handed = Books::List.create!(name: "Handed over", status: :unapproved)
    handed.update_columns(needs_human_at: Time.current)
    resolved = Books::List.create!(name: "Resolved by hand", status: :unapproved)
    resolved.update_columns(needs_human_at: Time.current, status: List.statuses[:active])
    waiting = Books::List.create!(name: "Still waiting", status: :unapproved)

    ids = Books::List.needing_a_person.where(id: [handed.id, resolved.id, waiting.id]).pluck(:id)
    assert_equal [handed.id], ids
  end

  test "covered_year and yearly_award cannot both be set" do
    list = Books::List.new(name: "Award list", covered_year: 2025, yearly_award: true)

    assert_not list.valid?
    assert list.errors[:covered_year].any?
  end

  test "covered_year cannot be set on a generated list" do
    %i[user_favorites year_top year_honorable_mention].each do |kind|
      list = Books::List.new(name: "Generated #{kind}", auto_generated_kind: kind, covered_year: 2025)

      assert_not list.valid?, kind.to_s
      assert_includes list.errors[:covered_year], "cannot be set on a generated list"
    end
    assert Books::List.new(name: "Generated", auto_generated_kind: :year_top, auto_generated_year: 2025).valid?
  end

  test "covered_year must be an integer between 1900 and next year" do
    [1899, Date.current.year + 2].each do |year|
      list = Books::List.new(name: "Out of range #{year}", covered_year: year)
      assert_not list.valid?, "#{year} should be invalid"
      assert list.errors[:covered_year].any?
    end

    assert Books::List.new(name: "In range", covered_year: 2025).valid?
  end

  test "a list that goes active without a year gets the current year" do
    travel_to Date.new(2026, 6, 1) do
      assert_equal 2026, Books::List.create!(name: "Active from birth", status: :active).year_published

      waiting = Books::List.create!(name: "Waiting", status: :unapproved)
      waiting.update!(status: :active)
      assert_equal 2026, waiting.reload.year_published
    end
  end

  test "an active list cannot be left without a year" do
    list = Books::List.create!(name: "Dated", status: :active, year_published: 1999)

    travel_to(Date.new(2026, 6, 1)) { list.update!(year_published: nil) }

    assert_equal 2026, list.reload.year_published
  end

  test "a list covering one year falls back to that year" do
    travel_to Date.new(2026, 6, 1) do
      list = Books::List.create!(name: "Best of 2025", status: :active, covered_year: 2025)

      assert_equal 2025, list.year_published
    end
  end

  test "a recorded year is kept when a list goes active" do
    list = Books::List.create!(name: "Dated", status: :unapproved, year_published: 1999)

    list.update!(status: :active)

    assert_equal 1999, list.reload.year_published
  end

  test "a list waiting for review keeps its blank year so the reviewer sees it is unknown" do
    assert_nil Books::List.create!(name: "Submitted", status: :unapproved).year_published
  end
end
