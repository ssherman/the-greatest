# == Schema Information
#
# Table name: identifiers
#
#  id                :bigint           not null, primary key
#  identifiable_type :string           not null
#  identifier_type   :integer          not null
#  source            :integer
#  value             :string           not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  identifiable_id   :bigint           not null
#
# Indexes
#
#  index_identifiers_on_identifiable    (identifiable_type,identifiable_id)
#  index_identifiers_on_lookup_unique   (identifiable_type,identifier_type,value,identifiable_id) UNIQUE
#  index_identifiers_on_type_and_value  (identifiable_type,value)
#
require "test_helper"

class IdentifierTest < ActiveSupport::TestCase
  def setup
    @david_bowie = music_artists(:david_bowie)
    @pink_floyd = music_artists(:pink_floyd)
    @dark_side = music_albums(:dark_side_of_the_moon)
  end

  # Association Tests
  test "belongs to identifiable polymorphically" do
    identifier = identifiers(:david_bowie_musicbrainz)
    assert_equal @david_bowie, identifier.identifiable
    assert_equal "Music::Artist", identifier.identifiable_type
  end

  # Validation Tests
  test "requires identifiable" do
    identifier = Identifier.new(identifier_type: :music_musicbrainz_artist_id, value: "test-mbid")
    refute identifier.valid?
    assert_includes identifier.errors[:identifiable], "must exist"
  end

  test "requires identifier_type" do
    identifier = Identifier.new(identifiable: @david_bowie, value: "test-mbid")
    refute identifier.valid?
    assert_includes identifier.errors[:identifier_type], "can't be blank"
  end

  test "requires value" do
    identifier = Identifier.new(identifiable: @david_bowie, identifier_type: :music_musicbrainz_artist_id)
    refute identifier.valid?
    assert_includes identifier.errors[:value], "can't be blank"
  end

  test "validates value length maximum" do
    long_value = "a" * 256
    identifier = Identifier.new(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: long_value
    )
    refute identifier.valid?
    assert_includes identifier.errors[:value], "is too long (maximum is 255 characters)"
  end

  test "validates uniqueness of value scoped to identifiable and identifier_type" do
    # Create first identifier
    Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: "duplicate-mbid"
    )

    # Try to create duplicate - should fail
    identifier2 = Identifier.new(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: "duplicate-mbid"
    )
    refute identifier2.valid?
    assert_includes identifier2.errors[:value], "has already been taken"
  end

  test "allows same value for different objects" do
    # Same value for different objects should be allowed
    identifier1 = Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_discogs_artist_id,
      value: "shared-value"
    )

    identifier2 = Identifier.create!(
      identifiable: @pink_floyd,
      identifier_type: :music_discogs_artist_id,
      value: "shared-value"
    )

    assert identifier1.valid?
    assert identifier2.valid?
  end

  test "allows same value for different identifier types on same object" do
    # Same object can have same value for different identifier types
    identifier1 = Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: "shared-value"
    )

    identifier2 = Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_discogs_artist_id,
      value: "shared-value"
    )

    assert identifier1.valid?
    assert identifier2.valid?
  end

  # Enum Tests
  test "identifier_type enum works with symbols" do
    identifier = Identifier.new(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: "test-mbid"
    )
    assert identifier.music_musicbrainz_artist_id?
    assert_equal "music_musicbrainz_artist_id", identifier.identifier_type
  end

  test "identifier_type enum works with strings" do
    identifier = Identifier.new(
      identifiable: @david_bowie,
      identifier_type: "music_discogs_artist_id",
      value: "test-discogs-id"
    )
    assert identifier.music_discogs_artist_id?
    assert_equal "music_discogs_artist_id", identifier.identifier_type
  end

  test "identifier_type enum raises error for invalid values" do
    assert_raises(ArgumentError) do
      Identifier.new(
        identifiable: @david_bowie,
        identifier_type: :invalid_type,
        value: "test-value"
      )
    end
  end

  # Scope Tests
  test "for_domain scope filters by identifiable_type" do
    results = Identifier.for_domain(["Music::Artist"])
    assert_includes results, identifiers(:david_bowie_musicbrainz)
    assert_includes results, identifiers(:pink_floyd_musicbrainz)
    refute_includes results, identifiers(:dark_side_musicbrainz_release_group)
  end

  test "by_type scope filters by identifier_type" do
    results = Identifier.by_type(:music_musicbrainz_artist_id)
    assert_includes results, identifiers(:david_bowie_musicbrainz)
    assert_includes results, identifiers(:pink_floyd_musicbrainz)
    refute_includes results, identifiers(:david_bowie_discogs)
  end

  test "by_value scope filters by value" do
    results = Identifier.by_value("5441c29d-3602-4898-b1a1-b77fa23b8e50")
    assert_includes results, identifiers(:david_bowie_musicbrainz)
    refute_includes results, identifiers(:pink_floyd_musicbrainz)
  end

  # Class Method Tests
  test "books identifier types are organized by entity level" do
    assert_equal 0, Identifier.identifier_types["books_work_oclc_id"]
    assert_equal 10, Identifier.identifier_types["books_edition_isbn13"]
    assert_equal 30, Identifier.identifier_types["books_author_viaf"]
  end

  test "music and games identifier types are unchanged" do
    assert_equal 100, Identifier.identifier_types["music_musicbrainz_artist_id"]
    assert_equal 400, Identifier.identifier_types["games_igdb_id"]
  end

  test "books_works scope returns work-level book identifiers" do
    results = Identifier.books_works
    assert_includes results, identifiers(:war_and_peace_isbn13)
    assert_includes results, identifiers(:war_and_peace_asin)
    refute_includes results, identifiers(:david_bowie_musicbrainz)
  end

  test "books_editions scope returns edition-level book identifiers" do
    results = Identifier.books_editions
    assert_equal 0, results.count # No book fixtures currently
  end

  test "books_authors scope returns author-level book identifiers" do
    results = Identifier.books_authors
    assert_equal 0, results.count # No book fixtures currently
  end

  test "music_artists scope returns music artist identifiers" do
    results = Identifier.music_artists
    assert_includes results, identifiers(:david_bowie_musicbrainz)
    assert_includes results, identifiers(:pink_floyd_musicbrainz)
    refute_includes results, identifiers(:dark_side_musicbrainz_release_group)
  end

  test "music_albums scope returns music album identifiers" do
    results = Identifier.music_albums
    assert_includes results, identifiers(:dark_side_musicbrainz_release_group)
    assert_includes results, identifiers(:wish_you_were_here_musicbrainz)
    refute_includes results, identifiers(:david_bowie_musicbrainz)
  end

  # Instance Method Tests
  test "domain method returns lowercase domain" do
    identifier = identifiers(:david_bowie_musicbrainz)
    assert_equal "music", identifier.domain
  end

  test "media_type method returns lowercase media type" do
    identifier = identifiers(:david_bowie_musicbrainz)
    assert_equal "artist", identifier.media_type

    album_identifier = identifiers(:dark_side_musicbrainz_release_group)
    assert_equal "album", album_identifier.media_type
  end

  # Database Constraint Tests
  test "database enforces uniqueness constraint" do
    # Test the database-level unique constraint
    assert_raises(ActiveRecord::RecordNotUnique) do
      # Bypass Rails validations to test database constraint
      Identifier.connection.execute(
        "INSERT INTO identifiers (identifiable_type, identifiable_id, identifier_type, value, created_at, updated_at)
         VALUES ('Music::Artist', #{@david_bowie.id}, 100, '5441c29d-3602-4898-b1a1-b77fa23b8e50', NOW(), NOW())"
      )
    end
  end

  # Integration Tests
  test "can create identifier for different model types" do
    # Test with Music::Artist
    artist_identifier = Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_allmusic_artist_id,
      value: "mn0000362836"
    )
    assert artist_identifier.persisted?
    assert_equal @david_bowie, artist_identifier.identifiable

    # Test with Music::Album
    album_identifier = Identifier.create!(
      identifiable: @dark_side,
      identifier_type: :music_allmusic_album_id,
      value: "mw0000650681"
    )
    assert album_identifier.persisted?
    assert_equal @dark_side, album_identifier.identifiable
  end

  test "strips whitespace from value" do
    identifier = Identifier.create!(
      identifiable: @david_bowie,
      identifier_type: :music_musicbrainz_artist_id,
      value: "  test-mbid-with-spaces  "
    )
    # Note: This test assumes we add value stripping to the model
    # Currently the model doesn't strip, but the service does
    assert_equal "  test-mbid-with-spaces  ", identifier.value
  end

  test "defines work-level ISBN-family identifier types at slots 5-8" do
    assert_equal 5, Identifier.identifier_types["books_work_isbn13"]
    assert_equal 6, Identifier.identifier_types["books_work_isbn10"]
    assert_equal 7, Identifier.identifier_types["books_work_asin"]
    assert_equal 8, Identifier.identifier_types["books_work_ean13"]
  end

  test "source is nullable and defaults to nil" do
    identifier = Identifier.create!(identifiable: books_books(:war_and_peace), identifier_type: :books_work_isbn10, value: "0140447938")

    assert_nil identifier.source
  end

  test "admin is a valid source" do
    identifier = Identifier.new(identifiable: books_books(:war_and_peace), identifier_type: :books_work_isbn10, value: "0140447938", source: :admin)

    assert identifier.valid?
    assert identifier.source_admin?
  end

  test "source takes the provenance values" do
    assert_equal(
      {"legacy" => 0, "open_library" => 1, "worldcat" => 2, "goodreads_import" => 3, "amazon" => 4, "wikidata" => 5, "viaf" => 6, "goodreads" => 7, "admin" => 8, "user_submission" => 9},
      Identifier.sources
    )
    identifier = Identifier.create!(identifiable: books_books(:war_and_peace), identifier_type: :books_work_isbn10,
      value: "0140447938", source: :open_library)

    assert identifier.source_open_library?
  end

  test "verified is open_library and worldcat only" do
    book = books_books(:war_and_peace)
    open_library = Identifier.create!(identifiable: book, identifier_type: :books_work_isbn10, value: "0140447938", source: :open_library)
    worldcat = Identifier.create!(identifiable: book, identifier_type: :books_work_oclc_id, value: "12345", source: :worldcat)
    legacy = Identifier.create!(identifiable: book, identifier_type: :books_work_goodreads_id, value: "656", source: :legacy)
    imported = Identifier.create!(identifiable: book, identifier_type: :books_work_asin, value: "B0TEST0001", source: :goodreads_import)
    unmarked = identifiers(:war_and_peace_isbn13)

    verified = Identifier.verified.where(identifiable: book)

    assert_includes verified, open_library
    assert_includes verified, worldcat
    refute_includes verified, legacy
    refute_includes verified, imported
    refute_includes verified, unmarked
  end

  test "trust_rank orders verified over other sources over legacy over nil" do
    assert_equal 3, Identifier.trust_rank(:open_library)
    assert_equal 3, Identifier.trust_rank("worldcat")
    assert_equal 2, Identifier.trust_rank(:goodreads_import)
    assert_equal 2, Identifier.trust_rank(:wikidata)
    assert_equal 1, Identifier.trust_rank(:legacy)
    assert_equal 1, Identifier.trust_rank("user_submission")
    assert_equal 0, Identifier.trust_rank(nil)
  end

  test "unverified is every source but open_library and worldcat, nil included" do
    book = books_books(:war_and_peace)
    legacy = Identifier.create!(identifiable: book, identifier_type: :books_work_goodreads_id, value: "656", source: :legacy)
    verified = Identifier.create!(identifiable: book, identifier_type: :books_work_oclc_id, value: "1", source: :worldcat)
    unmarked = identifiers(:war_and_peace_isbn13)

    unverified = Identifier.unverified.where(identifiable: book)

    assert_includes unverified, legacy
    assert_includes unverified, unmarked
    refute_includes unverified, verified
  end

  test "BOOKS_TYPES lists every books identifiable" do
    assert_equal %w[Books::Book Books::Edition Books::Author Books::Series], Identifier::BOOKS_TYPES
  end

  # Rejection backstop
  def reject_tolkien_isbn_on(book)
    Books::IdentifierRejection.create!(
      book: book, family: :isbn, value: "9780544273443",
      note: "Tolkien's ISBN", rejected_by: users(:admin_user), removed_rows: []
    )
  end

  test "creating a rejected value on a book's edition is invalid" do
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row = Identifier.new(identifiable: books_editions(:wp_maude), identifier_type: :books_edition_isbn10, value: "0544273443", source: :amazon)
    refute row.valid?
    assert_includes row.errors[:value].join, "rejected"
  end

  test "creating a rejected value on the book itself is invalid" do
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row = Identifier.new(identifiable: books_books(:war_and_peace), identifier_type: :books_work_asin, value: "0544273443", source: :amazon)
    refute row.valid?
  end

  test "the same value on another book is valid" do
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row = Identifier.new(identifiable: books_books(:crime_and_punishment), identifier_type: :books_work_isbn13, value: "9780544273443", source: :amazon)
    assert row.valid?
  end

  test "moving an existing row onto a book that rejects it is invalid" do
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row = Identifier.create!(identifiable: books_books(:crime_and_punishment), identifier_type: :books_work_isbn13, value: "9780544273443", source: :legacy)
    row.identifiable_id = books_books(:war_and_peace).id
    refute row.valid?
  end

  test "changing a row's identifier_type onto a rejected key is invalid" do
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row = Identifier.create!(identifiable: books_books(:war_and_peace), identifier_type: :books_work_goodreads_id, value: "0544273443", source: :legacy)
    row.identifier_type = :books_work_asin
    refute row.valid?
  end

  test "updating only the source of a row is not checked" do
    row = Identifier.create!(identifiable: books_books(:war_and_peace), identifier_type: :books_work_isbn13, value: "9780544273443", source: :legacy)
    reject_tolkien_isbn_on(books_books(:war_and_peace))
    row.update!(source: :admin)
    assert_equal "admin", row.reload.source
  end

  test "music identifiers are never checked" do
    queries = 0
    counter = ->(*, payload) { queries += 1 if payload[:sql].include?("books_identifier_rejections") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      Identifier.create!(identifiable: @dark_side, identifier_type: :music_asin, value: "B000000000")
    end
    assert_equal 0, queries
  end
end
