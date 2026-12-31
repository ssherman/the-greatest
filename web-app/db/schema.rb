# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_31_063212) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "ai_chats", force: :cascade do |t|
    t.integer "chat_type", default: 0, null: false
    t.string "model", null: false
    t.integer "provider", default: 0, null: false
    t.decimal "temperature", precision: 3, scale: 2, default: "0.2", null: false
    t.boolean "json_mode", default: false, null: false
    t.jsonb "response_schema"
    t.jsonb "messages"
    t.jsonb "raw_responses"
    t.string "parent_type"
    t.bigint "parent_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "parameters"
    t.index ["parent_type", "parent_id"], name: "index_ai_chats_on_parent"
    t.index ["user_id"], name: "index_ai_chats_on_user_id"
  end

  create_table "alternate_titles", force: :cascade do |t|
    t.bigint "titleable_id", null: false
    t.string "title", null: false
    t.string "normalized_title", null: false
    t.integer "source", null: false
    t.integer "status", default: 0, null: false
    t.integer "verdict"
    t.integer "category"
    t.float "confidence"
    t.text "reason"
    t.bigint "ai_chat_id"
    t.integer "decided_by"
    t.bigint "decided_by_user_id"
    t.datetime "decided_at"
    t.datetime "judged_at"
    t.datetime "undo_checked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "titleable_type", null: false
    t.index ["ai_chat_id"], name: "index_alternate_titles_on_ai_chat_id"
    t.index ["decided_by_user_id"], name: "index_alternate_titles_on_decided_by_user_id"
    t.index ["status"], name: "index_alternate_titles_on_status"
    t.index ["titleable_type", "titleable_id", "normalized_title"], name: "index_alternate_titles_on_titleable_and_normalized_title", unique: true
    t.index ["titleable_type", "titleable_id"], name: "index_alternate_titles_on_titleable_type_and_titleable_id"
  end

  create_table "api_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.string "token_digest", null: false
    t.string "token_prefix", null: false
    t.string "scopes", default: [], null: false, array: true
    t.datetime "expires_at"
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_api_tokens_on_user_id"
  end

  create_table "billing_plans", force: :cascade do |t|
    t.integer "kind", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.integer "interval"
    t.integer "amount_cents"
    t.string "currency", default: "usd", null: false
    t.string "stripe_price_id", null: false
    t.string "stripe_lookup_key"
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_billing_plans_on_key", unique: true
    t.index ["stripe_price_id"], name: "index_billing_plans_on_stripe_price_id", unique: true
  end

  create_table "books_author_countries", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.bigint "country_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "country_id"], name: "index_books_author_countries_on_author_id_and_country_id", unique: true
    t.index ["author_id"], name: "index_books_author_countries_on_author_id"
    t.index ["country_id"], name: "index_books_author_countries_on_country_id"
  end

  create_table "books_author_duplicate_checks", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.string "latin_key"
    t.bigint "seen_book_keys", default: [], null: false, array: true
    t.bigint "seen_author_ids", default: [], null: false, array: true
    t.integer "books_count", default: 0, null: false
    t.integer "pairs_raised", default: 0, null: false
    t.jsonb "low_confidence", default: [], null: false
    t.bigint "ai_chat_id"
    t.datetime "checked_at"
    t.datetime "attempted_at"
    t.datetime "latin_asked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_chat_id"], name: "index_books_author_duplicate_checks_on_ai_chat_id"
    t.index ["author_id"], name: "index_books_author_duplicate_checks_on_author_id", unique: true
  end

  create_table "books_author_relationships", force: :cascade do |t|
    t.bigint "from_author_id", null: false
    t.bigint "to_author_id", null: false
    t.integer "relation_type", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["from_author_id", "to_author_id", "relation_type"], name: "index_books_author_relationships_unique", unique: true
    t.index ["from_author_id"], name: "index_books_author_relationships_on_from_author_id"
    t.index ["to_author_id"], name: "index_books_author_relationships_on_to_author_id"
  end

  create_table "books_authors", force: :cascade do |t|
    t.string "name", null: false
    t.string "sort_name"
    t.string "slug", null: false
    t.integer "kind", default: 0, null: false
    t.integer "birth_year"
    t.integer "death_year"
    t.text "description"
    t.string "alternate_names", default: [], null: false, array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "exclude_from_rankings", default: false, null: false
    t.integer "gender"
    t.boolean "provisional", default: false, null: false
    t.string "name_keys", default: [], null: false, array: true
    t.index "lower((name)::text)", name: "index_books_authors_on_lower_name"
    t.index ["alternate_names"], name: "index_books_authors_on_alternate_names", using: :gin
    t.index ["gender"], name: "index_books_authors_on_gender"
    t.index ["kind"], name: "index_books_authors_on_kind"
    t.index ["name_keys"], name: "index_books_authors_on_name_keys", using: :gin
    t.index ["provisional"], name: "index_books_authors_on_provisional", where: "provisional"
    t.index ["slug"], name: "index_books_authors_on_slug", unique: true
  end

  create_table "books_book_authors", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.bigint "author_id", null: false
    t.integer "position"
    t.integer "role", default: 0, null: false
    t.string "credited_as"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id"], name: "index_books_book_authors_on_author_id"
    t.index ["book_id", "author_id"], name: "index_books_book_authors_on_book_id_and_author_id", unique: true
    t.index ["book_id"], name: "index_books_book_authors_on_book_id"
  end

  create_table "books_book_countries", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.bigint "country_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id", "country_id"], name: "index_books_book_countries_on_book_id_and_country_id", unique: true
    t.index ["book_id"], name: "index_books_book_countries_on_book_id"
    t.index ["country_id"], name: "index_books_book_countries_on_country_id"
  end

  create_table "books_book_relationships", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.bigint "related_book_id", null: false
    t.integer "relation_type", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id", "related_book_id", "relation_type"], name: "index_books_book_relationships_unique", unique: true
    t.index ["book_id"], name: "index_books_book_relationships_on_book_id"
    t.index ["related_book_id"], name: "index_books_book_relationships_on_related_book_id"
  end

  create_table "books_book_submissions", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "user_list_id"
    t.bigint "book_id"
    t.bigint "match_decision_id"
    t.bigint "user_list_item_id"
    t.integer "input_method", null: false
    t.text "raw_input"
    t.string "typed_title"
    t.jsonb "typed_author_names", default: []
    t.bigint "goodreads_book_id"
    t.string "asin"
    t.string "isbn13"
    t.string "isbn10"
    t.string "resolved_title"
    t.jsonb "resolved_author_names", default: []
    t.jsonb "supplied"
    t.jsonb "lookup", default: {}
    t.string "signature"
    t.string "fingerprint"
    t.integer "status", default: 0, null: false
    t.integer "review_status", default: 0, null: false
    t.boolean "created_book", default: false, null: false
    t.text "error"
    t.datetime "processing_started_at"
    t.datetime "next_attempt_at"
    t.datetime "announced_at"
    t.datetime "dismissed_at"
    t.bigint "reviewed_by_id"
    t.integer "reviewed_via"
    t.datetime "reviewed_at"
    t.text "review_note"
    t.jsonb "review_sources", default: []
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.bigint "claimed_by_id"
    t.integer "attempts", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "blocked_fetches", default: 0, null: false
    t.integer "sweeps", default: 0, null: false
    t.integer "fetch_errors", default: 0, null: false
    t.integer "claims", default: 0, null: false
    t.integer "origin", default: 0, null: false
    t.bigint "list_id"
    t.integer "list_position"
    t.bigint "list_item_id"
    t.index ["book_id"], name: "index_books_book_submissions_on_book_id"
    t.index ["claimed_by_id"], name: "index_books_book_submissions_on_claimed_by_id"
    t.index ["list_id"], name: "index_books_book_submissions_on_list_id"
    t.index ["list_item_id"], name: "index_books_book_submissions_on_list_item_id"
    t.index ["match_decision_id"], name: "index_books_book_submissions_on_match_decision_id"
    t.index ["reviewed_by_id"], name: "index_books_book_submissions_on_reviewed_by_id"
    t.index ["signature"], name: "index_books_book_submissions_on_signature"
    t.index ["status", "review_status"], name: "index_books_book_submissions_on_status_and_review_status"
    t.index ["user_id", "created_at"], name: "index_books_book_submissions_on_user_id_and_created_at"
    t.index ["user_list_id"], name: "index_books_book_submissions_on_user_list_id"
    t.index ["user_list_item_id"], name: "index_books_book_submissions_on_user_list_item_id"
    t.check_constraint "user_list_id IS NULL OR list_id IS NULL", name: "book_submissions_one_list_target"
  end

  create_table "books_books", force: :cascade do |t|
    t.string "title", null: false
    t.string "subtitle"
    t.string "sort_title"
    t.string "alternate_titles", default: [], null: false, array: true
    t.string "slug", null: false
    t.text "description"
    t.integer "first_published_year"
    t.bigint "original_language_id"
    t.integer "book_kind", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "default_edition_id"
    t.integer "book_length"
    t.string "page_range"
    t.integer "word_count"
    t.datetime "amazon_enriched_at"
    t.boolean "provisional", default: false, null: false
    t.integer "user_list_users_count", default: 0, null: false
    t.index "lower((title)::text)", name: "index_books_books_on_lower_title"
    t.index ["alternate_titles"], name: "index_books_books_on_alternate_titles", using: :gin
    t.index ["book_kind"], name: "index_books_books_on_book_kind"
    t.index ["default_edition_id"], name: "index_books_books_on_default_edition_id"
    t.index ["first_published_year"], name: "index_books_books_on_first_published_year"
    t.index ["original_language_id"], name: "index_books_books_on_original_language_id"
    t.index ["provisional"], name: "index_books_books_on_provisional", where: "provisional"
    t.index ["slug"], name: "index_books_books_on_slug", unique: true
    t.index ["user_list_users_count"], name: "index_books_books_on_user_list_users_count"
  end

  create_table "books_countries", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.string "labels", default: [], null: false, array: true
    t.integer "book_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_count"], name: "index_books_countries_on_book_count"
    t.index ["labels"], name: "index_books_countries_on_labels", using: :gin
    t.index ["slug"], name: "index_books_countries_on_slug", unique: true
  end

  create_table "books_credits", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.string "creditable_type", null: false
    t.bigint "creditable_id", null: false
    t.integer "role", default: 0, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id", "role"], name: "index_books_credits_on_author_id_and_role"
    t.index ["author_id"], name: "index_books_credits_on_author_id"
    t.index ["creditable_type", "creditable_id"], name: "index_books_credits_on_creditable"
  end

  create_table "books_edition_candidates", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.string "edition_key", null: false
    t.string "work_key"
    t.string "title"
    t.string "subtitle"
    t.string "language_code"
    t.integer "publish_year"
    t.jsonb "identifiers", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id", "edition_key"], name: "index_books_edition_candidates_on_book_id_and_edition_key", unique: true
    t.index ["book_id"], name: "index_books_edition_candidates_on_book_id"
  end

  create_table "books_editions", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.string "title"
    t.string "subtitle"
    t.integer "edition_type", default: 0, null: false
    t.bigint "language_id"
    t.integer "book_binding"
    t.integer "publication_year"
    t.integer "volume_number"
    t.integer "page_count"
    t.integer "popularity"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "publisher_name"
    t.index ["book_id"], name: "index_books_editions_on_book_id"
    t.index ["edition_type"], name: "index_books_editions_on_edition_type"
    t.index ["language_id"], name: "index_books_editions_on_language_id"
    t.index ["volume_number"], name: "index_books_editions_on_volume_number"
  end

  create_table "books_goodreads_editions", force: :cascade do |t|
    t.bigint "goodreads_book_id", null: false
    t.string "signature", null: false
    t.string "title", null: false
    t.string "series_name"
    t.string "series_number"
    t.string "primary_author", null: false
    t.string "additional_authors", default: [], null: false, array: true
    t.string "isbn13"
    t.string "isbn10"
    t.integer "original_publication_year"
    t.integer "year_published"
    t.string "publisher"
    t.string "book_format"
    t.integer "pages"
    t.bigint "book_id"
    t.bigint "match_decision_id"
    t.datetime "resolved_at"
    t.integer "resolution"
    t.integer "verification", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "pending_import_id"
    t.datetime "lookup_requested_at"
    t.datetime "lookup_after"
    t.index ["book_id"], name: "index_books_goodreads_editions_on_book_id"
    t.index ["goodreads_book_id", "signature"], name: "idx_on_goodreads_book_id_signature_8e389d2d73", unique: true
    t.index ["lookup_requested_at"], name: "index_books_goodreads_editions_on_lookup_requested_at_pending", where: "(verification = 1)"
    t.index ["match_decision_id"], name: "index_books_goodreads_editions_on_match_decision_id"
    t.index ["pending_import_id"], name: "index_books_goodreads_editions_on_pending_import_id"
    t.index ["signature"], name: "index_books_goodreads_editions_on_signature"
  end

  create_table "books_goodreads_import_records", force: :cascade do |t|
    t.bigint "import_id", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.integer "action", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["import_id", "record_type", "record_id"], name: "index_books_goodreads_import_records_uniqueness", unique: true
    t.index ["record_type", "record_id"], name: "index_books_goodreads_import_records_on_record"
  end

  create_table "books_goodreads_import_rows", force: :cascade do |t|
    t.bigint "import_id", null: false
    t.integer "row_number", null: false
    t.bigint "goodreads_edition_id"
    t.jsonb "raw", default: {}, null: false
    t.string "exclusive_shelf"
    t.string "shelves", default: [], null: false, array: true
    t.jsonb "shelf_positions", default: {}, null: false
    t.decimal "rating", precision: 3, scale: 2
    t.text "review_body"
    t.date "date_read"
    t.date "date_added"
    t.integer "read_count"
    t.string "notes", default: [], null: false, array: true
    t.integer "outcome", default: 0, null: false
    t.string "outcome_detail"
    t.text "error"
    t.jsonb "applied", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "replay_finding"
    t.bigint "legacy_book_id"
    t.integer "lookup_failures", default: 0, null: false
    t.integer "match_failures", default: 0, null: false
    t.datetime "retry_at"
    t.index ["goodreads_edition_id"], name: "index_books_goodreads_import_rows_on_goodreads_edition_id"
    t.index ["import_id", "row_number"], name: "index_books_goodreads_import_rows_on_import_id_and_row_number", unique: true
    t.index ["legacy_book_id"], name: "index_books_goodreads_import_rows_on_legacy_book_id"
    t.index ["replay_finding"], name: "index_books_goodreads_import_rows_on_replay_finding"
  end

  create_table "books_goodreads_imports", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "source", default: 0, null: false
    t.integer "legacy_import_id"
    t.integer "status", default: 0, null: false
    t.text "error"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.integer "review_status", default: 0, null: false
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.integer "rows_count", default: 0, null: false
    t.integer "editions_count", default: 0, null: false
    t.integer "matched_count", default: 0, null: false
    t.integer "created_count", default: 0, null: false
    t.integer "flagged_count", default: 0, null: false
    t.integer "parked_count", default: 0, null: false
    t.integer "skipped_count", default: 0, null: false
    t.integer "ai_calls_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "finishes_legacy_import_id"
    t.integer "run_failures", default: 0, null: false
    t.datetime "retry_at"
    t.integer "lookups", default: 0, null: false
    t.integer "run_number", default: 0, null: false
    t.jsonb "shelf_lists", default: {}, null: false
    t.bigint "ordered_item_id"
    t.jsonb "list_orders", default: {}, null: false
    t.integer "total_rows"
    t.boolean "email_when_done", default: false, null: false
    t.datetime "emailed_at"
    t.index ["finishes_legacy_import_id"], name: "index_books_goodreads_imports_on_finishes_legacy_import_id", unique: true, where: "(finishes_legacy_import_id IS NOT NULL)"
    t.index ["legacy_import_id"], name: "index_books_goodreads_imports_on_legacy_import_id", unique: true, where: "(legacy_import_id IS NOT NULL)"
    t.index ["reviewed_by_id"], name: "index_books_goodreads_imports_on_reviewed_by_id"
    t.index ["user_id"], name: "index_books_goodreads_imports_on_user_id"
    t.index ["user_id"], name: "index_books_goodreads_imports_one_in_progress_per_user", unique: true, where: "(status = ANY (ARRAY[0, 1, 2, 3, 4]))"
  end

  create_table "books_goodreads_pages", force: :cascade do |t|
    t.bigint "goodreads_book_id", null: false
    t.integer "source", default: 0, null: false
    t.integer "outcome", null: false
    t.datetime "fetched_at", null: false
    t.integer "http_status"
    t.integer "parser_version"
    t.string "title"
    t.jsonb "series", default: [], null: false
    t.jsonb "authors", default: [], null: false
    t.integer "original_publication_year"
    t.string "isbn13"
    t.string "isbn10"
    t.string "asin"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "description"
    t.integer "page_count"
    t.string "format"
    t.bigint "best_book_id"
    t.jsonb "genres", default: [], null: false
    t.string "cover_url"
    t.index ["goodreads_book_id"], name: "index_books_goodreads_pages_on_goodreads_book_id", unique: true
  end

  create_table "books_goodreads_searches", force: :cascade do |t|
    t.string "query", null: false
    t.integer "outcome", null: false
    t.datetime "fetched_at", null: false
    t.integer "http_status"
    t.integer "parser_version"
    t.jsonb "rows", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["query"], name: "index_books_goodreads_searches_on_query", unique: true
  end

  create_table "books_identifier_rejections", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.integer "family", null: false
    t.string "value", null: false
    t.text "note", null: false
    t.bigint "rejected_by_id", null: false
    t.jsonb "removed_rows", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id", "family", "value"], name: "idx_on_book_id_family_value_90ab4730d1", unique: true
    t.index ["book_id"], name: "index_books_identifier_rejections_on_book_id"
    t.index ["rejected_by_id"], name: "index_books_identifier_rejections_on_rejected_by_id"
  end

  create_table "books_merge_snapshots", force: :cascade do |t|
    t.string "item_type", null: false
    t.bigint "source_id", null: false
    t.bigint "target_id", null: false
    t.jsonb "before", default: {}, null: false
    t.jsonb "after", default: {}, null: false
    t.jsonb "added", default: {}, null: false
    t.bigint "affected_ranking_configuration_ids", default: [], null: false, array: true
    t.bigint "merged_by_id"
    t.integer "merged_via"
    t.datetime "undone_at"
    t.bigint "undone_by_id"
    t.text "undo_note"
    t.jsonb "undo_report"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_books_merge_snapshots_on_created_at"
    t.index ["item_type", "source_id"], name: "index_books_merge_snapshots_live_source", unique: true, where: "(undone_at IS NULL)"
    t.index ["item_type", "target_id"], name: "index_books_merge_snapshots_on_item_type_and_target_id"
    t.index ["merged_by_id"], name: "index_books_merge_snapshots_on_merged_by_id"
    t.index ["undone_by_id"], name: "index_books_merge_snapshots_on_undone_by_id"
  end

  create_table "books_profiles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "public", default: false, null: false
    t.string "display_name"
    t.boolean "show_stats", default: false, null: false
    t.boolean "show_favorites", default: false, null: false
    t.boolean "show_goals", default: false, null: false
    t.boolean "show_reading_now", default: false, null: false
    t.boolean "show_taste", default: false, null: false
    t.boolean "show_recently_read", default: false, null: false
    t.boolean "show_top_rated", default: false, null: false
    t.boolean "show_reviews", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "show_canon_progress", default: false, null: false
    t.index ["user_id"], name: "index_books_profiles_on_user_id", unique: true
  end

  create_table "books_publisher_intake_runs", force: :cascade do |t|
    t.string "source", null: false
    t.integer "kind", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.boolean "baseline", default: false, null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at"
    t.text "error"
    t.jsonb "counts", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["source", "started_at"], name: "index_books_publisher_intake_runs_on_source_and_started_at"
  end

  create_table "books_publisher_listings", force: :cascade do |t|
    t.string "source", null: false
    t.string "url", null: false
    t.string "external_key"
    t.integer "state", default: 1, null: false
    t.string "signal"
    t.integer "outcome"
    t.integer "http_status"
    t.integer "parser_version"
    t.integer "last_attempt_outcome"
    t.datetime "last_attempt_at"
    t.integer "attempts", default: 0, null: false
    t.datetime "queued_at"
    t.datetime "first_seen_at", null: false
    t.datetime "last_seen_at", null: false
    t.datetime "read_at"
    t.bigint "publisher_title_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["publisher_title_id"], name: "index_books_publisher_listings_on_publisher_title_id"
    t.index ["source", "external_key"], name: "index_books_publisher_listings_on_source_and_external_key"
    t.index ["source", "state"], name: "index_books_publisher_listings_on_source_and_state"
    t.index ["source", "url"], name: "index_books_publisher_listings_on_source_and_url", unique: true
  end

  create_table "books_publisher_titles", force: :cascade do |t|
    t.string "source", null: false
    t.string "source_key"
    t.string "isbn13s", default: [], null: false, array: true
    t.string "title"
    t.string "subtitle"
    t.jsonb "contributors", default: [], null: false
    t.date "on_sale_on"
    t.jsonb "formats", default: [], null: false
    t.string "imprint_name"
    t.string "publisher_name"
    t.string "language"
    t.jsonb "genres", default: [], null: false
    t.string "series_name"
    t.string "series_position"
    t.string "age_range"
    t.text "description"
    t.string "cover_url"
    t.integer "status", default: 0, null: false
    t.integer "hold_reason"
    t.datetime "first_read_at"
    t.datetime "last_read_at"
    t.integer "parser_version"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["isbn13s"], name: "index_books_publisher_titles_on_isbn13s", using: :gin
    t.index ["on_sale_on"], name: "index_books_publisher_titles_on_on_sale_on"
    t.index ["source", "source_key"], name: "index_books_publisher_titles_on_source_and_source_key", unique: true, where: "(source_key IS NOT NULL)"
    t.index ["source", "status"], name: "index_books_publisher_titles_on_source_and_status"
  end

  create_table "books_reading_goals", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.text "description"
    t.integer "target_count", null: false
    t.date "starts_on", null: false
    t.date "ends_on", null: false
    t.boolean "public", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "public", "starts_on", "ends_on"], name: "index_books_reading_goals_for_public_date_lookup"
    t.index ["user_id"], name: "index_books_reading_goals_on_user_id"
    t.check_constraint "ends_on >= starts_on", name: "books_reading_goals_dates_ordered"
    t.check_constraint "target_count > 0", name: "books_reading_goals_target_count_positive"
  end

  create_table "books_rebuild_book_surveys", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.integer "classification", null: false
    t.integer "edition_count", default: 0, null: false
    t.integer "row_count", default: 0, null: false
    t.jsonb "groups", default: [], null: false
    t.boolean "title_agrees"
    t.boolean "authors_agree"
    t.boolean "wrong_book", default: false, null: false
    t.datetime "surveyed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id"], name: "index_books_rebuild_book_surveys_on_book_id", unique: true
    t.index ["classification"], name: "index_books_rebuild_book_surveys_on_classification"
    t.index ["wrong_book"], name: "index_books_rebuild_book_surveys_on_wrong_book"
  end

  create_table "books_rebuild_edition_evidences", force: :cascade do |t|
    t.bigint "goodreads_book_id", null: false
    t.string "signature", null: false
    t.string "isbn13"
    t.integer "world_cat", null: false
    t.string "world_cat_title"
    t.string "world_cat_creator"
    t.integer "world_cat_year"
    t.string "ol_work_keys", default: [], null: false, array: true
    t.datetime "checked_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["goodreads_book_id", "signature"], name: "index_books_rebuild_edition_evidences_on_natural_key", unique: true
  end

  create_table "books_repair_verdicts", force: :cascade do |t|
    t.integer "kind", null: false
    t.string "subject_key", null: false
    t.jsonb "payload", default: {}, null: false
    t.integer "decided_by", null: false
    t.integer "confidence"
    t.integer "status", default: 0, null: false
    t.text "reason"
    t.bigint "ai_chat_id"
    t.bigint "decided_by_user_id"
    t.datetime "reviewed_at"
    t.datetime "applied_at"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "superseded_at"
    t.integer "reviewed_via"
    t.index "((payload ->> 'book_id'::text))", name: "index_books_repair_verdicts_on_reimport_match_book", where: "(kind = 7)"
    t.index "((payload ->> 'created_book_id'::text))", name: "index_books_repair_verdicts_on_reimport_match_created_book", where: "(kind = 7)"
    t.index "((payload ->> 'from_book_id'::text))", name: "index_books_repair_verdicts_on_reimport_row_source", where: "(kind = 8)"
    t.index "((payload ->> 'target_id'::text))", name: "index_books_repair_verdicts_on_merge_target", where: "(kind = 1)"
    t.index "((payload ->> 'to_book_id'::text))", name: "index_books_repair_verdicts_on_reimport_row_destination", where: "(kind = 8)"
    t.index "((payload ->> 'user_id'::text))", name: "index_books_repair_verdicts_on_reimport_row_user", where: "(kind = 8)"
    t.index ["kind", "subject_key"], name: "index_books_repair_verdicts_on_kind_and_subject_key", unique: true
    t.index ["status", "kind"], name: "index_books_repair_verdicts_on_status_and_kind"
  end

  create_table "books_series", force: :cascade do |t|
    t.string "title", null: false
    t.string "slug", null: false
    t.text "description"
    t.bigint "representative_book_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "deleted", default: false, null: false
    t.bigint "merged_into_id"
    t.index ["deleted"], name: "index_books_series_on_deleted"
    t.index ["merged_into_id"], name: "index_books_series_on_merged_into_id"
    t.index ["representative_book_id"], name: "index_books_series_on_representative_book_id"
    t.index ["slug"], name: "index_books_series_on_slug", unique: true
    t.index ["title"], name: "index_books_series_on_title"
  end

  create_table "books_series_books", force: :cascade do |t|
    t.bigint "series_id", null: false
    t.bigint "book_id", null: false
    t.decimal "position", precision: 8, scale: 2
    t.string "position_label"
    t.boolean "numbered", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["book_id"], name: "index_books_series_books_on_book_id"
    t.index ["series_id", "book_id"], name: "index_books_series_books_on_series_id_and_book_id", unique: true
    t.index ["series_id"], name: "index_books_series_books_on_series_id"
  end

  create_table "books_verification_findings", force: :cascade do |t|
    t.bigint "verification_id", null: false
    t.bigint "book_id", null: false
    t.integer "kind", null: false
    t.integer "identifier_type", null: false
    t.string "value", null: false
    t.bigint "identifier_id"
    t.integer "source"
    t.integer "previous_source"
    t.bigint "other_book_id"
    t.string "work_key"
    t.jsonb "evidence", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "undone_at"
    t.integer "undo_action"
    t.index ["book_id"], name: "index_books_verification_findings_on_book_id"
    t.index ["kind"], name: "index_books_verification_findings_on_kind"
    t.index ["other_book_id"], name: "index_books_verification_findings_on_other_book_id"
    t.index ["verification_id", "kind", "identifier_type", "value"], name: "index_books_verification_findings_unique", unique: true
    t.index ["verification_id"], name: "index_books_verification_findings_on_verification_id"
  end

  create_table "books_verifications", force: :cascade do |t|
    t.bigint "book_id", null: false
    t.integer "work_outcome", null: false
    t.integer "lookup"
    t.string "old_keys", default: [], null: false, array: true
    t.string "new_key"
    t.string "duplicate_keys", default: [], null: false, array: true
    t.bigint "pair_book_id"
    t.jsonb "author_changes", default: {}, null: false
    t.string "dump_date"
    t.integer "matcher_version"
    t.string "run_id", null: false
    t.integer "attempts", default: 1, null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "confirmed_on_abstain", default: false, null: false
    t.integer "cohort", default: 0, null: false
    t.integer "stage", default: 0, null: false
    t.text "stage_error"
    t.integer "added_count", default: 0, null: false
    t.integer "confirmed_count", default: 0, null: false
    t.integer "candidate_count", default: 0, null: false
    t.integer "wrong_count", default: 0, null: false
    t.boolean "lump_suspect", default: false, null: false
    t.string "worldcat_dump_date"
    t.datetime "checked_at"
    t.datetime "second_chance_at"
    t.integer "prior_outcome"
    t.string "prior_keys", default: [], null: false, array: true
    t.index ["book_id"], name: "index_books_verifications_on_book_id", unique: true
    t.index ["lump_suspect"], name: "index_books_verifications_on_lump_suspect"
    t.index ["run_id"], name: "index_books_verifications_on_run_id"
    t.index ["stage"], name: "index_books_verifications_on_stage"
    t.index ["work_outcome"], name: "index_books_verifications_on_work_outcome"
  end

  create_table "buy_links", force: :cascade do |t|
    t.string "purchasable_type", null: false
    t.bigint "purchasable_id", null: false
    t.integer "store", null: false
    t.string "code"
    t.integer "status", default: 0, null: false
    t.datetime "checked_at"
    t.string "legacy_code"
    t.string "pinned_code"
    t.boolean "hidden", default: false, null: false
    t.string "variantable_type"
    t.bigint "variantable_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["purchasable_type", "purchasable_id", "store"], name: "index_buy_links_on_purchasable_and_store", unique: true
    t.index ["store", "status", "checked_at"], name: "index_buy_links_on_store_and_status_and_checked_at"
    t.index ["variantable_type", "variantable_id"], name: "index_buy_links_on_variantable_type_and_variantable_id"
  end

  create_table "categories", force: :cascade do |t|
    t.string "type", null: false
    t.string "name", null: false
    t.string "slug"
    t.text "description"
    t.integer "category_type", default: 0
    t.integer "import_source"
    t.string "alternative_names", default: [], array: true
    t.integer "item_count", default: 0
    t.boolean "deleted", default: false
    t.bigint "parent_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "merged_into_id"
    t.index ["category_type"], name: "index_categories_on_category_type"
    t.index ["deleted"], name: "index_categories_on_deleted"
    t.index ["merged_into_id"], name: "index_categories_on_merged_into_id"
    t.index ["name"], name: "index_categories_on_name"
    t.index ["parent_id"], name: "index_categories_on_parent_id"
    t.index ["slug"], name: "index_categories_on_slug"
    t.index ["type", "slug"], name: "index_categories_on_type_and_slug"
    t.index ["type"], name: "index_categories_on_type"
  end

  create_table "category_cleanup_decisions", force: :cascade do |t|
    t.bigint "category_id", null: false
    t.string "run", null: false
    t.string "stage", null: false
    t.integer "action", null: false
    t.integer "decided_by", null: false
    t.integer "status", default: 0, null: false
    t.string "new_name"
    t.bigint "target_category_id"
    t.string "parent_chain", default: [], null: false, array: true
    t.integer "new_category_type"
    t.string "place_kind"
    t.boolean "ambiguous", default: false, null: false
    t.text "reason"
    t.bigint "ai_chat_id"
    t.jsonb "category_snapshot", default: {}, null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "extra_target_ids", default: [], null: false, array: true
    t.jsonb "split_assignments", default: {}, null: false
    t.index ["ai_chat_id"], name: "index_category_cleanup_decisions_on_ai_chat_id"
    t.index ["category_id"], name: "index_category_cleanup_decisions_on_category_id"
    t.index ["run", "category_id"], name: "index_category_cleanup_decisions_on_run_and_category_id"
    t.index ["run", "stage"], name: "index_category_cleanup_decisions_on_run_and_stage"
    t.index ["run", "status"], name: "index_category_cleanup_decisions_on_run_and_status"
    t.index ["target_category_id"], name: "index_category_cleanup_decisions_on_target_category_id"
  end

  create_table "category_items", force: :cascade do |t|
    t.bigint "category_id", null: false
    t.string "item_type", null: false
    t.bigint "item_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "source", default: 0, null: false
    t.index ["category_id", "item_type", "item_id"], name: "index_category_items_on_category_id_and_item_type_and_item_id", unique: true
    t.index ["category_id"], name: "index_category_items_on_category_id"
    t.index ["item_type", "item_id"], name: "index_category_items_on_item_type_and_item_id"
  end

  create_table "cleared_fields", force: :cascade do |t|
    t.string "clearable_type", null: false
    t.bigint "clearable_id", null: false
    t.string "field_name", null: false
    t.bigint "cleared_by_id"
    t.integer "cleared_via", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["clearable_type", "clearable_id", "field_name"], name: "index_cleared_fields_on_clearable_and_field_name", unique: true
    t.index ["cleared_by_id"], name: "index_cleared_fields_on_cleared_by_id"
  end

  create_table "contact_messages", force: :cascade do |t|
    t.bigint "user_id"
    t.string "email", null: false
    t.text "message", null: false
    t.integer "domain", null: false
    t.integer "status", default: 0, null: false
    t.datetime "replied_at"
    t.string "submitter_ip"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain", "created_at"], name: "index_contact_messages_on_domain_and_created_at"
    t.index ["status", "created_at"], name: "index_contact_messages_on_status_and_created_at"
    t.index ["user_id"], name: "index_contact_messages_on_user_id"
  end

  create_table "correction_fields", force: :cascade do |t|
    t.bigint "correction_id", null: false
    t.string "field_name", null: false
    t.jsonb "old_value"
    t.jsonb "new_value"
    t.integer "status", default: 0, null: false
    t.datetime "applied_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["correction_id", "field_name"], name: "index_correction_fields_on_correction_id_and_field_name", unique: true
    t.index ["correction_id"], name: "index_correction_fields_on_correction_id"
  end

  create_table "corrections", force: :cascade do |t|
    t.string "correctable_type", null: false
    t.bigint "correctable_id", null: false
    t.bigint "user_id"
    t.bigint "resolved_by_id"
    t.text "notes"
    t.integer "status", default: 0, null: false
    t.datetime "resolved_at"
    t.text "resolution_notes"
    t.string "submitter_ip"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.integer "claims", default: 0, null: false
    t.bigint "claimed_by_id"
    t.integer "source", default: 0, null: false
    t.string "source_queue"
    t.index ["claimed_by_id"], name: "index_corrections_on_claimed_by_id"
    t.index ["correctable_type", "correctable_id"], name: "index_corrections_on_correctable"
    t.index ["resolved_by_id"], name: "index_corrections_on_resolved_by_id"
    t.index ["status", "created_at"], name: "index_corrections_on_status_and_created_at"
    t.index ["user_id"], name: "index_corrections_on_user_id"
  end

  create_table "csv_exports", force: :cascade do |t|
    t.bigint "ranking_configuration_id", null: false
    t.integer "status", default: 0, null: false
    t.datetime "requested_at"
    t.datetime "generated_at"
    t.integer "row_count"
    t.bigint "byte_size"
    t.text "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "rerun_requested", default: false, null: false
    t.index ["ranking_configuration_id"], name: "index_csv_exports_on_ranking_configuration_id", unique: true
  end

  create_table "descriptions", force: :cascade do |t|
    t.string "describable_type", null: false
    t.bigint "describable_id", null: false
    t.integer "kind", default: 0, null: false
    t.string "locale", default: "en", null: false
    t.integer "source", null: false
    t.string "source_name"
    t.text "content", null: false
    t.integer "rank", default: 0, null: false
    t.string "source_url"
    t.integer "license"
    t.datetime "retrieved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["describable_type", "describable_id", "kind", "locale", "source", "source_name"], name: "index_descriptions_on_describable_and_key", unique: true, nulls_not_distinct: true
    t.index ["describable_type", "describable_id", "kind", "locale"], name: "index_descriptions_one_preferred_per_key", unique: true, where: "(rank = 1)"
    t.index ["describable_type", "describable_id"], name: "index_descriptions_on_describable"
    t.check_constraint "length(btrim(content, ' \t\n\r\f\v'::text)) > 0", name: "descriptions_content_not_blank"
    t.check_constraint "source = 9 AND source_name IS NOT NULL OR source <> 9 AND source_name IS NULL", name: "descriptions_source_name_matches_source"
  end

  create_table "domain_roles", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.integer "domain", null: false
    t.integer "permission_level", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_domain_roles_on_domain"
    t.index ["permission_level"], name: "index_domain_roles_on_permission_level"
    t.index ["user_id", "domain"], name: "index_domain_roles_on_user_id_and_domain", unique: true
    t.index ["user_id"], name: "index_domain_roles_on_user_id"
  end

  create_table "donations", force: :cascade do |t|
    t.bigint "user_id"
    t.integer "amount_cents", null: false
    t.string "currency", default: "usd", null: false
    t.integer "status", default: 0, null: false
    t.string "stripe_payment_intent_id"
    t.string "stripe_checkout_session_id"
    t.string "email"
    t.string "domain"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stripe_payment_intent_id"], name: "index_donations_on_stripe_payment_intent_id", unique: true, where: "(stripe_payment_intent_id IS NOT NULL)"
    t.index ["user_id"], name: "index_donations_on_user_id"
  end

  create_table "duplicate_candidates", force: :cascade do |t|
    t.string "item_type", null: false
    t.bigint "item_a_id", null: false
    t.bigint "item_b_id", null: false
    t.integer "source", null: false
    t.integer "status", default: 0, null: false
    t.jsonb "evidence", default: {}, null: false
    t.integer "occurrences", default: 1, null: false
    t.bigint "match_decision_id"
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.text "resolution_note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "resolved_via"
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.integer "claims", default: 0, null: false
    t.datetime "needs_human_at"
    t.text "needs_human_reason"
    t.bigint "claimed_by_id"
    t.index ["claimed_by_id"], name: "index_duplicate_candidates_on_claimed_by_id"
    t.index ["item_type", "item_a_id", "item_b_id"], name: "index_duplicate_candidates_on_pair", unique: true
    t.index ["item_type", "item_b_id"], name: "index_duplicate_candidates_on_type_and_b"
    t.index ["match_decision_id"], name: "index_duplicate_candidates_on_match_decision_id"
    t.index ["resolved_by_id"], name: "index_duplicate_candidates_on_resolved_by_id"
    t.index ["status", "created_at"], name: "index_duplicate_candidates_on_status_and_created_at"
    t.check_constraint "item_a_id < item_b_id", name: "duplicate_candidates_a_before_b"
  end

  create_table "enrichment_requests", force: :cascade do |t|
    t.string "enrichable_type", null: false
    t.bigint "enrichable_id", null: false
    t.string "kind", null: false
    t.integer "version", default: 1, null: false
    t.integer "status", default: 0, null: false
    t.integer "priority", default: 1000000, null: false
    t.string "reason", null: false
    t.string "fingerprint"
    t.string "outcome"
    t.text "note"
    t.jsonb "answer"
    t.text "error"
    t.jsonb "sources", default: [], null: false
    t.bigint "enrichment_id"
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.integer "attempts", default: 0, null: false
    t.bigint "claimed_by_id"
    t.bigint "resolved_by_id"
    t.integer "resolved_via"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["claimed_by_id"], name: "index_enrichment_requests_on_claimed_by_id"
    t.index ["enrichable_type", "enrichable_id", "kind"], name: "index_enrichment_requests_one_per_record_and_kind", unique: true
    t.index ["enrichment_id"], name: "index_enrichment_requests_on_enrichment_id"
    t.index ["kind", "status", "priority", "id"], name: "idx_on_kind_status_priority_id_ac9b960249"
    t.index ["resolved_by_id"], name: "index_enrichment_requests_on_resolved_by_id"
  end

  create_table "enrichments", force: :cascade do |t|
    t.string "enrichable_type", null: false
    t.bigint "enrichable_id", null: false
    t.string "kind", null: false
    t.integer "mode", default: 0, null: false
    t.integer "outcome", null: false
    t.boolean "recognized"
    t.integer "confidence"
    t.jsonb "facts", default: {}, null: false
    t.jsonb "citations", default: [], null: false
    t.string "provider"
    t.string "model"
    t.bigint "ai_chat_id"
    t.text "error"
    t.string "reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "match_decision_id"
    t.bigint "workflow_step_id"
    t.index ["ai_chat_id"], name: "index_enrichments_on_ai_chat_id"
    t.index ["enrichable_type", "enrichable_id"], name: "index_enrichments_on_enrichable"
    t.index ["kind"], name: "index_enrichments_on_kind"
    t.index ["match_decision_id"], name: "index_enrichments_on_match_decision_id"
    t.index ["mode", "created_at"], name: "index_enrichments_on_mode_and_created_at"
    t.index ["outcome"], name: "index_enrichments_on_outcome"
    t.index ["workflow_step_id"], name: "index_enrichments_on_workflow_step_id"
  end

  create_table "external_links", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "url", null: false
    t.integer "price_cents"
    t.integer "source"
    t.string "source_name"
    t.integer "link_category"
    t.string "parent_type", null: false
    t.bigint "parent_id", null: false
    t.bigint "submitted_by_id"
    t.boolean "public", default: true, null: false
    t.integer "click_count", default: 0, null: false
    t.jsonb "metadata", default: "{}"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["click_count"], name: "index_external_links_on_click_count", order: :desc
    t.index ["parent_type", "parent_id"], name: "index_external_links_on_parent"
    t.index ["parent_type", "parent_id"], name: "index_external_links_on_parent_type_and_parent_id"
    t.index ["public"], name: "index_external_links_on_public"
    t.index ["source"], name: "index_external_links_on_source"
    t.index ["submitted_by_id"], name: "index_external_links_on_submitted_by_id"
  end

  create_table "external_records", force: :cascade do |t|
    t.integer "source", null: false
    t.string "source_id", null: false
    t.jsonb "payload", null: false
    t.integer "schema_version", default: 1, null: false
    t.datetime "fetched_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.binary "raw"
    t.index "((payload ->> 'language'::text)), ((payload ->> 'title'::text))", name: "index_external_records_on_wikipedia_language_and_title", where: "(source = 2)"
    t.index ["source", "fetched_at"], name: "index_external_records_on_source_and_fetched_at"
    t.index ["source", "source_id"], name: "index_external_records_on_source_and_source_id", unique: true
  end

  create_table "friendly_id_slugs", force: :cascade do |t|
    t.string "slug", null: false
    t.integer "sluggable_id", null: false
    t.string "sluggable_type", limit: 50
    t.string "scope"
    t.datetime "created_at"
    t.index ["slug", "sluggable_type", "scope"], name: "index_friendly_id_slugs_on_slug_and_sluggable_type_and_scope", unique: true
    t.index ["slug", "sluggable_type"], name: "index_friendly_id_slugs_on_slug_and_sluggable_type"
    t.index ["sluggable_type", "sluggable_id"], name: "index_friendly_id_slugs_on_sluggable_type_and_sluggable_id"
  end

  create_table "games_companies", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.string "country", limit: 2
    t.integer "year_founded"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_games_companies_on_lower_name"
    t.index ["name"], name: "index_games_companies_on_name"
    t.index ["slug"], name: "index_games_companies_on_slug", unique: true
  end

  create_table "games_game_companies", force: :cascade do |t|
    t.bigint "game_id", null: false
    t.bigint "company_id", null: false
    t.boolean "developer", default: false, null: false
    t.boolean "publisher", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_games_game_companies_on_company_id"
    t.index ["developer"], name: "index_games_game_companies_on_developer"
    t.index ["game_id", "company_id"], name: "index_games_game_companies_on_game_and_company", unique: true
    t.index ["game_id"], name: "index_games_game_companies_on_game_id"
    t.index ["publisher"], name: "index_games_game_companies_on_publisher"
  end

  create_table "games_game_platforms", force: :cascade do |t|
    t.bigint "game_id", null: false
    t.bigint "platform_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["game_id", "platform_id"], name: "index_games_game_platforms_on_game_and_platform", unique: true
    t.index ["game_id"], name: "index_games_game_platforms_on_game_id"
    t.index ["platform_id"], name: "index_games_game_platforms_on_platform_id"
  end

  create_table "games_games", force: :cascade do |t|
    t.string "title", null: false
    t.string "slug", null: false
    t.text "description"
    t.integer "release_year"
    t.integer "game_type", default: 0, null: false
    t.bigint "parent_game_id"
    t.bigint "series_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((title)::text)", name: "index_games_games_on_lower_title"
    t.index ["game_type"], name: "index_games_games_on_game_type"
    t.index ["parent_game_id"], name: "index_games_games_on_parent_game_id"
    t.index ["release_year"], name: "index_games_games_on_release_year"
    t.index ["series_id"], name: "index_games_games_on_series_id"
    t.index ["slug"], name: "index_games_games_on_slug", unique: true
  end

  create_table "games_platforms", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "abbreviation"
    t.integer "platform_family"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["platform_family"], name: "index_games_platforms_on_platform_family"
    t.index ["slug"], name: "index_games_platforms_on_slug", unique: true
  end

  create_table "games_series", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_games_series_on_name"
    t.index ["slug"], name: "index_games_series_on_slug", unique: true
  end

  create_table "human_set_fields", force: :cascade do |t|
    t.string "settable_type", null: false
    t.bigint "settable_id", null: false
    t.string "field_name", null: false
    t.bigint "set_by_id"
    t.integer "set_via", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["set_by_id"], name: "index_human_set_fields_on_set_by_id"
    t.index ["settable_type", "settable_id", "field_name"], name: "index_human_set_fields_on_settable_and_field_name", unique: true
  end

  create_table "identifiers", force: :cascade do |t|
    t.string "identifiable_type", null: false
    t.bigint "identifiable_id", null: false
    t.integer "identifier_type", null: false
    t.string "value", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "source"
    t.index ["identifiable_type", "identifiable_id"], name: "index_identifiers_on_identifiable"
    t.index ["identifiable_type", "identifier_type", "value", "identifiable_id"], name: "index_identifiers_on_lookup_unique", unique: true
    t.index ["identifiable_type", "value"], name: "index_identifiers_on_type_and_value"
  end

  create_table "images", force: :cascade do |t|
    t.string "parent_type", null: false
    t.bigint "parent_id", null: false
    t.text "notes"
    t.json "metadata", default: {}
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "primary", default: false, null: false
    t.index ["parent_type", "parent_id", "primary"], name: "index_images_on_parent_and_primary"
    t.index ["parent_type", "parent_id"], name: "index_images_on_parent"
  end

  create_table "languages", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "iso_639_1", limit: 2
    t.string "iso_639_3", limit: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["iso_639_3"], name: "index_languages_on_iso_639_3", unique: true
    t.index ["name"], name: "index_languages_on_name"
    t.index ["slug"], name: "index_languages_on_slug", unique: true
  end

  create_table "legacy_id_maps", force: :cascade do |t|
    t.string "model", null: false
    t.bigint "legacy_id", null: false
    t.bigint "new_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["model", "legacy_id"], name: "index_legacy_id_maps_on_model_and_legacy_id", unique: true
  end

  create_table "legacy_sync_watermarks", force: :cascade do |t|
    t.string "key", null: false
    t.bigint "value", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_legacy_sync_watermarks_on_key", unique: true
  end

  create_table "list_audits", force: :cascade do |t|
    t.bigint "list_id", null: false
    t.bigint "user_id"
    t.integer "status", default: 0, null: false
    t.integer "verdict"
    t.datetime "lease_expires_at"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.jsonb "before"
    t.jsonb "after"
    t.jsonb "field_changes"
    t.text "note"
    t.jsonb "sources", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["list_id"], name: "index_list_audits_on_list_id"
    t.index ["list_id"], name: "index_list_audits_one_open_per_list", unique: true, where: "(status = 0)"
    t.index ["status", "finished_at"], name: "index_list_audits_on_status_and_finished_at"
    t.index ["user_id"], name: "index_list_audits_on_user_id"
  end

  create_table "list_items", force: :cascade do |t|
    t.bigint "list_id", null: false
    t.string "listable_type"
    t.bigint "listable_id"
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "metadata", default: {}
    t.boolean "verified", default: false, null: false
    t.index ["list_id", "listable_type", "listable_id"], name: "index_list_items_on_list_and_listable_unique", unique: true
    t.index ["list_id", "position"], name: "index_list_items_on_list_id_and_position"
    t.index ["list_id"], name: "index_list_items_on_list_id"
    t.index ["listable_type", "listable_id"], name: "index_list_items_on_listable"
  end

  create_table "list_penalties", force: :cascade do |t|
    t.bigint "list_id", null: false
    t.bigint "penalty_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["list_id", "penalty_id"], name: "index_list_penalties_on_list_and_penalty", unique: true
    t.index ["list_id"], name: "index_list_penalties_on_list_id"
    t.index ["penalty_id"], name: "index_list_penalties_on_penalty_id"
  end

  create_table "lists", force: :cascade do |t|
    t.string "type", null: false
    t.string "name", null: false
    t.text "description"
    t.string "source"
    t.string "url"
    t.integer "status", default: 0, null: false
    t.integer "estimated_quality", default: 0, null: false
    t.boolean "high_quality_source"
    t.boolean "category_specific"
    t.boolean "location_specific"
    t.integer "year_published"
    t.boolean "yearly_award"
    t.integer "number_of_voters"
    t.boolean "voter_count_unknown"
    t.boolean "voter_names_unknown"
    t.text "raw_content"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "submitted_by_id"
    t.text "simplified_content"
    t.jsonb "items_json"
    t.string "musicbrainz_series_id"
    t.integer "num_years_covered"
    t.boolean "voter_count_estimated"
    t.jsonb "wizard_state", default: {}
    t.boolean "creator_specific"
    t.string "source_country_origin"
    t.datetime "activated_at"
    t.integer "auto_generated_kind"
    t.datetime "submitted_at"
    t.string "submitter_email"
    t.string "submitter_ip"
    t.integer "auto_generated_year"
    t.text "voter_details"
    t.boolean "items_need_revision", default: false, null: false
    t.boolean "activate_after_audit", default: false, null: false
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.bigint "claimed_by_id"
    t.integer "claims", default: 0, null: false
    t.datetime "needs_human_at"
    t.integer "covered_year"
    t.index ["activated_at"], name: "index_lists_on_activated_at"
    t.index ["claimed_by_id"], name: "index_lists_on_claimed_by_id"
    t.index ["covered_year"], name: "index_lists_on_covered_year"
    t.index ["submitted_at"], name: "index_lists_on_submitted_at"
    t.index ["submitted_by_id"], name: "index_lists_on_submitted_by_id"
    t.index ["type", "auto_generated_kind", "auto_generated_year"], name: "index_lists_on_type_and_auto_generated_kind_and_year", unique: true, where: "(auto_generated_kind IS NOT NULL)", nulls_not_distinct: true
  end

  create_table "match_decisions", force: :cascade do |t|
    t.string "finder", null: false
    t.string "record_type"
    t.bigint "record_id"
    t.string "subject_type"
    t.bigint "subject_id"
    t.integer "outcome", null: false
    t.integer "confidence", null: false
    t.integer "decided_by", null: false
    t.boolean "verify", default: false, null: false
    t.jsonb "query", default: {}, null: false
    t.jsonb "candidates", default: [], null: false
    t.integer "selected_index"
    t.text "reason"
    t.bigint "ai_chat_id"
    t.string "sources_failed", default: [], null: false, array: true
    t.boolean "needs_review", default: false, null: false
    t.datetime "reviewed_at"
    t.bigint "reviewed_by_id"
    t.text "review_note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "verdict"
    t.integer "reviewed_via"
    t.string "lease_token"
    t.datetime "lease_expires_at"
    t.bigint "claimed_by_id"
    t.integer "claims", default: 0, null: false
    t.datetime "needs_human_at"
    t.text "needs_human_reason"
    t.index ["ai_chat_id"], name: "index_match_decisions_on_ai_chat_id"
    t.index ["claimed_by_id"], name: "index_match_decisions_on_claimed_by_id"
    t.index ["created_at"], name: "index_match_decisions_on_created_at"
    t.index ["finder"], name: "index_match_decisions_on_finder"
    t.index ["needs_review", "reviewed_at"], name: "index_match_decisions_on_needs_review_and_reviewed_at"
    t.index ["record_type", "record_id"], name: "index_match_decisions_on_record"
    t.index ["reviewed_by_id"], name: "index_match_decisions_on_reviewed_by_id"
    t.index ["subject_type", "subject_id"], name: "index_match_decisions_on_subject"
  end

  create_table "memberships", force: :cascade do |t|
    t.bigint "user_id"
    t.integer "source", default: 0, null: false
    t.integer "status", null: false
    t.integer "interval"
    t.string "stripe_subscription_id"
    t.string "stripe_customer_id"
    t.datetime "current_period_end"
    t.datetime "canceled_at"
    t.boolean "cancel_at_period_end", default: false, null: false
    t.string "origin_domain"
    t.datetime "welcome_email_sent_at"
    t.datetime "ended_email_sent_at"
    t.datetime "stripe_synced_at"
    t.text "note"
    t.bigint "granted_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["granted_by_id"], name: "index_memberships_on_granted_by_id"
    t.index ["stripe_customer_id"], name: "index_memberships_on_stripe_customer_id"
    t.index ["stripe_subscription_id"], name: "index_memberships_on_stripe_subscription_id", unique: true, where: "(stripe_subscription_id IS NOT NULL)"
    t.index ["user_id", "source"], name: "index_memberships_one_grant_per_user_per_source", unique: true, where: "((source <> 0) AND (user_id IS NOT NULL))"
    t.index ["user_id", "status"], name: "index_memberships_on_user_id_and_status"
    t.index ["user_id"], name: "index_memberships_on_user_id"
  end

  create_table "movies_credits", force: :cascade do |t|
    t.bigint "person_id", null: false
    t.string "creditable_type", null: false
    t.bigint "creditable_id", null: false
    t.integer "role", default: 0, null: false
    t.integer "position"
    t.string "character_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["creditable_type", "creditable_id"], name: "index_movies_credits_on_creditable"
    t.index ["creditable_type", "creditable_id"], name: "index_movies_credits_on_creditable_type_and_creditable_id"
    t.index ["person_id", "role"], name: "index_movies_credits_on_person_id_and_role"
    t.index ["person_id"], name: "index_movies_credits_on_person_id"
  end

  create_table "movies_movies", force: :cascade do |t|
    t.string "title", null: false
    t.string "slug", null: false
    t.text "description"
    t.integer "release_year"
    t.integer "runtime_minutes"
    t.integer "rating"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["rating"], name: "index_movies_movies_on_rating"
    t.index ["release_year"], name: "index_movies_movies_on_release_year"
    t.index ["slug"], name: "index_movies_movies_on_slug", unique: true
  end

  create_table "movies_people", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.date "born_on"
    t.date "died_on"
    t.string "country", limit: 2
    t.integer "gender"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["gender"], name: "index_movies_people_on_gender"
    t.index ["slug"], name: "index_movies_people_on_slug", unique: true
  end

  create_table "movies_releases", force: :cascade do |t|
    t.bigint "movie_id", null: false
    t.string "release_name"
    t.integer "release_format", default: 0, null: false
    t.integer "runtime_minutes"
    t.date "release_date"
    t.jsonb "metadata"
    t.boolean "is_primary", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["is_primary"], name: "index_movies_releases_on_is_primary"
    t.index ["movie_id", "release_name", "release_format"], name: "index_movies_releases_on_movie_and_name_and_format", unique: true
    t.index ["movie_id"], name: "index_movies_releases_on_movie_id"
    t.index ["release_date"], name: "index_movies_releases_on_release_date"
    t.index ["release_format"], name: "index_movies_releases_on_release_format"
  end

  create_table "music_album_artists", force: :cascade do |t|
    t.bigint "album_id", null: false
    t.bigint "artist_id", null: false
    t.integer "position", default: 1
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["album_id", "artist_id"], name: "index_music_album_artists_on_album_id_and_artist_id", unique: true
    t.index ["album_id", "position"], name: "index_music_album_artists_on_album_id_and_position"
    t.index ["album_id"], name: "index_music_album_artists_on_album_id"
    t.index ["artist_id"], name: "index_music_album_artists_on_artist_id"
  end

  create_table "music_albums", force: :cascade do |t|
    t.string "title", null: false
    t.string "slug", null: false
    t.text "description"
    t.integer "release_year"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((title)::text)", name: "index_music_albums_on_lower_title"
    t.index ["release_year"], name: "index_music_albums_on_release_year"
    t.index ["slug"], name: "index_music_albums_on_slug", unique: true
  end

  create_table "music_artists", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.integer "kind", default: 0, null: false
    t.string "country", limit: 2
    t.date "born_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "year_died"
    t.integer "year_formed"
    t.integer "year_disbanded"
    t.index "lower((name)::text)", name: "index_music_artists_on_lower_name"
    t.index ["kind"], name: "index_music_artists_on_kind"
    t.index ["slug"], name: "index_music_artists_on_slug", unique: true
  end

  create_table "music_credits", force: :cascade do |t|
    t.bigint "artist_id", null: false
    t.string "creditable_type", null: false
    t.bigint "creditable_id", null: false
    t.integer "role", default: 0, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["artist_id", "role"], name: "index_music_credits_on_artist_id_and_role"
    t.index ["artist_id"], name: "index_music_credits_on_artist_id"
    t.index ["creditable_type", "creditable_id"], name: "index_music_credits_on_creditable"
    t.index ["creditable_type", "creditable_id"], name: "index_music_credits_on_creditable_type_and_creditable_id"
  end

  create_table "music_memberships", force: :cascade do |t|
    t.bigint "artist_id", null: false
    t.bigint "member_id", null: false
    t.date "joined_on"
    t.date "left_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["artist_id", "member_id", "joined_on"], name: "index_music_memberships_on_artist_member_joined", unique: true
    t.index ["artist_id"], name: "index_music_memberships_on_artist_id"
    t.index ["member_id"], name: "index_music_memberships_on_member_id"
  end

  create_table "music_releases", force: :cascade do |t|
    t.bigint "album_id", null: false
    t.string "release_name"
    t.integer "format", default: 0, null: false
    t.jsonb "metadata"
    t.date "release_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "country"
    t.integer "status", default: 0, null: false
    t.string "labels", default: [], array: true
    t.index ["album_id"], name: "index_music_releases_on_album_id"
    t.index ["country"], name: "index_music_releases_on_country"
    t.index ["status"], name: "index_music_releases_on_status"
  end

  create_table "music_song_artists", force: :cascade do |t|
    t.bigint "song_id", null: false
    t.bigint "artist_id", null: false
    t.integer "position", default: 1
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["artist_id"], name: "index_music_song_artists_on_artist_id"
    t.index ["song_id", "artist_id"], name: "index_music_song_artists_on_song_id_and_artist_id", unique: true
    t.index ["song_id", "position"], name: "index_music_song_artists_on_song_id_and_position"
    t.index ["song_id"], name: "index_music_song_artists_on_song_id"
  end

  create_table "music_song_relationships", force: :cascade do |t|
    t.bigint "song_id", null: false
    t.bigint "related_song_id", null: false
    t.integer "relation_type", default: 0, null: false
    t.bigint "source_release_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["related_song_id"], name: "index_music_song_relationships_on_related_song_id"
    t.index ["song_id", "related_song_id", "relation_type"], name: "index_music_song_relationships_on_song_related_type", unique: true
    t.index ["song_id"], name: "index_music_song_relationships_on_song_id"
    t.index ["source_release_id"], name: "index_music_song_relationships_on_source_release_id"
  end

  create_table "music_songs", force: :cascade do |t|
    t.string "title", null: false
    t.string "slug", null: false
    t.text "description"
    t.integer "duration_secs"
    t.integer "release_year"
    t.string "isrc", limit: 12
    t.text "lyrics"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "notes"
    t.index "lower((title)::text)", name: "index_music_songs_on_lower_title"
    t.index ["isrc"], name: "index_music_songs_on_isrc", unique: true, where: "(isrc IS NOT NULL)"
    t.index ["release_year"], name: "index_music_songs_on_release_year"
    t.index ["slug"], name: "index_music_songs_on_slug", unique: true
  end

  create_table "music_tracks", force: :cascade do |t|
    t.bigint "release_id", null: false
    t.bigint "song_id", null: false
    t.integer "medium_number", default: 1, null: false
    t.integer "position", null: false
    t.integer "length_secs"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["release_id", "medium_number", "position"], name: "index_music_tracks_on_release_medium_position", unique: true
    t.index ["release_id"], name: "index_music_tracks_on_release_id"
    t.index ["song_id"], name: "index_music_tracks_on_song_id"
  end

  create_table "news_post_topics", force: :cascade do |t|
    t.bigint "news_post_id", null: false
    t.bigint "news_topic_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["news_post_id", "news_topic_id"], name: "index_news_post_topics_on_news_post_id_and_news_topic_id", unique: true
    t.index ["news_post_id"], name: "index_news_post_topics_on_news_post_id"
    t.index ["news_topic_id"], name: "index_news_post_topics_on_news_topic_id"
  end

  create_table "news_posts", force: :cascade do |t|
    t.integer "domain", null: false
    t.string "title", null: false
    t.string "slug", null: false
    t.text "body", null: false
    t.text "summary"
    t.datetime "published_at"
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain", "published_at"], name: "index_news_posts_on_domain_and_published_at", order: { published_at: :desc }
    t.index ["domain", "slug"], name: "index_news_posts_on_domain_and_slug", unique: true
    t.index ["user_id"], name: "index_news_posts_on_user_id"
  end

  create_table "news_topics", force: :cascade do |t|
    t.integer "domain", null: false
    t.string "name", null: false
    t.string "slug", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain", "slug"], name: "index_news_topics_on_domain_and_slug", unique: true
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.bigint "resource_owner_id", null: false
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.bigint "connection_id", null: false
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["connection_id"], name: "index_oauth_access_grants_on_connection_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.bigint "resource_owner_id"
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.bigint "connection_id", null: false
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["connection_id"], name: "index_oauth_access_tokens_on_connection_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret"
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "oauth_connections", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "oauth_application_id", null: false
    t.string "resource", null: false
    t.string "scopes", default: [], null: false, array: true
    t.datetime "approved_at", null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["oauth_application_id"], name: "index_oauth_connections_on_oauth_application_id"
    t.index ["user_id", "oauth_application_id", "resource"], name: "index_oauth_connections_on_user_app_resource", unique: true
    t.index ["user_id"], name: "index_oauth_connections_on_user_id"
  end

  create_table "penalties", force: :cascade do |t|
    t.string "type", null: false
    t.string "name", null: false
    t.text "description"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "dynamic_type"
    t.integer "category"
    t.text "guidance"
    t.index ["category"], name: "index_penalties_on_category"
    t.index ["type"], name: "index_penalties_on_type"
    t.index ["user_id"], name: "index_penalties_on_user_id"
  end

  create_table "penalty_applications", force: :cascade do |t|
    t.bigint "penalty_id", null: false
    t.bigint "ranking_configuration_id", null: false
    t.integer "value", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["penalty_id", "ranking_configuration_id"], name: "index_penalty_applications_on_penalty_and_config", unique: true
    t.index ["penalty_id"], name: "index_penalty_applications_on_penalty_id"
    t.index ["ranking_configuration_id"], name: "index_penalty_applications_on_ranking_configuration_id"
  end

  create_table "ranked_items", force: :cascade do |t|
    t.integer "rank"
    t.decimal "score", precision: 10, scale: 2
    t.string "item_type", null: false
    t.bigint "item_id", null: false
    t.bigint "ranking_configuration_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["item_id", "item_type", "ranking_configuration_id"], name: "index_ranked_items_on_item_and_ranking_config_unique", unique: true
    t.index ["item_type", "item_id"], name: "index_ranked_items_on_item"
    t.index ["ranking_configuration_id", "rank"], name: "index_ranked_items_on_config_and_rank"
    t.index ["ranking_configuration_id", "score"], name: "index_ranked_items_on_config_and_score"
    t.index ["ranking_configuration_id"], name: "index_ranked_items_on_ranking_configuration_id"
  end

  create_table "ranked_lists", force: :cascade do |t|
    t.integer "weight"
    t.bigint "list_id", null: false
    t.bigint "ranking_configuration_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "calculated_weight_details"
    t.index ["list_id", "ranking_configuration_id"], name: "index_ranked_lists_on_list_and_config_unique", unique: true
    t.index ["list_id"], name: "index_ranked_lists_on_list_id"
    t.index ["ranking_configuration_id"], name: "index_ranked_lists_on_ranking_configuration_id"
  end

  create_table "ranking_archives", force: :cascade do |t|
    t.string "type", null: false
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.bigint "item_ids", default: [], null: false, array: true
    t.integer "positions", default: [], null: false, array: true
    t.decimal "scores", precision: 10, scale: 2, default: [], null: false, array: true
    t.integer "items_count", default: 0, null: false
    t.datetime "captured_at", null: false
    t.date "period"
    t.bigint "ranking_configuration_id"
    t.integer "legacy_ranking_configuration_id"
    t.boolean "hidden", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["legacy_ranking_configuration_id"], name: "index_ranking_archives_on_legacy_config", unique: true, where: "(legacy_ranking_configuration_id IS NOT NULL)"
    t.index ["ranking_configuration_id", "period"], name: "index_ranking_archives_on_config_and_period", unique: true, where: "(period IS NOT NULL)"
    t.index ["ranking_configuration_id"], name: "index_ranking_archives_on_ranking_configuration_id"
    t.index ["type", "hidden", "captured_at"], name: "index_ranking_archives_on_type_and_hidden_and_captured_at"
    t.index ["type", "slug"], name: "index_ranking_archives_on_type_and_slug", unique: true
  end

  create_table "ranking_configurations", force: :cascade do |t|
    t.string "type", null: false
    t.string "name", null: false
    t.text "description"
    t.boolean "global", default: true, null: false
    t.boolean "primary", default: false, null: false
    t.boolean "archived", default: false, null: false
    t.datetime "published_at"
    t.integer "algorithm_version", default: 1, null: false
    t.decimal "exponent", precision: 10, scale: 2, default: "3.0", null: false
    t.decimal "bonus_pool_percentage", precision: 10, scale: 2, default: "3.0", null: false
    t.integer "min_list_weight", default: 1, null: false
    t.integer "list_limit"
    t.boolean "apply_list_dates_penalty", default: true, null: false
    t.integer "max_list_dates_penalty_age", default: 50
    t.integer "max_list_dates_penalty_percentage", default: 80
    t.boolean "inherit_penalties", default: true, null: false
    t.bigint "inherited_from_id"
    t.bigint "user_id"
    t.bigint "primary_mapped_list_id"
    t.bigint "secondary_mapped_list_id"
    t.integer "primary_mapped_list_cutoff_limit"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "year"
    t.integer "secondary_mapped_list_cutoff_limit"
    t.boolean "user_shared", default: false, null: false
    t.integer "refresh_status", default: 0, null: false
    t.boolean "needs_refresh", default: false, null: false
    t.datetime "refresh_requested_at"
    t.datetime "last_refreshed_at"
    t.text "last_refresh_error"
    t.integer "voter_count_full_credit"
    t.decimal "voter_count_curve_exponent", precision: 10, scale: 2, default: "1.5", null: false
    t.integer "typical_list_length"
    t.index ["inherited_from_id"], name: "index_ranking_configurations_on_inherited_from_id"
    t.index ["primary_mapped_list_id"], name: "index_ranking_configurations_on_primary_mapped_list_id"
    t.index ["secondary_mapped_list_id"], name: "index_ranking_configurations_on_secondary_mapped_list_id"
    t.index ["type", "global"], name: "index_ranking_configurations_on_type_and_global"
    t.index ["type", "primary"], name: "index_ranking_configurations_on_type_and_primary"
    t.index ["type", "user_id"], name: "index_ranking_configurations_on_type_and_user_id"
    t.index ["user_id"], name: "index_ranking_configurations_on_user_id"
    t.index ["year"], name: "index_ranking_configurations_on_books_year", unique: true, where: "(((type)::text = 'Books::RankingConfiguration'::text) AND global AND (NOT archived) AND (year IS NOT NULL))"
  end

  create_table "recommendation_configs", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "type", null: false
    t.jsonb "criteria", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "type"], name: "index_recommendation_configs_on_user_id_and_type", unique: true
  end

  create_table "recommendation_item_neighbors", force: :cascade do |t|
    t.bigint "recommendation_model_id", null: false
    t.bigint "item_id", null: false
    t.bigint "neighbor_id", null: false
    t.float "weight", null: false
    t.index ["recommendation_model_id", "item_id"], name: "idx_on_recommendation_model_id_item_id_65911a84a9"
  end

  create_table "recommendation_models", force: :cascade do |t|
    t.string "domain", null: false
    t.string "version", null: false
    t.jsonb "manifest", default: {}, null: false
    t.integer "state", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain", "state"], name: "index_recommendation_models_on_domain_and_state"
    t.index ["domain", "version"], name: "index_recommendation_models_on_domain_and_version", unique: true
  end

  create_table "record_redirects", force: :cascade do |t|
    t.string "item_type", null: false
    t.bigint "from_id", null: false
    t.bigint "to_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["item_type", "from_id"], name: "index_record_redirects_on_item_type_and_from_id", unique: true
    t.index ["item_type", "to_id"], name: "index_record_redirects_on_item_type_and_to_id"
  end

  create_table "review_summaries", force: :cascade do |t|
    t.string "reviewable_type", null: false
    t.bigint "reviewable_id", null: false
    t.integer "ratings_count", default: 0, null: false
    t.decimal "ratings_sum", precision: 10, scale: 2, default: "0.0", null: false
    t.integer "text_reviews_count", default: 0, null: false
    t.integer "rating_1_count", default: 0, null: false
    t.integer "rating_2_count", default: 0, null: false
    t.integer "rating_3_count", default: 0, null: false
    t.integer "rating_4_count", default: 0, null: false
    t.integer "rating_5_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["reviewable_type", "reviewable_id"], name: "index_review_summaries_on_reviewable", unique: true
  end

  create_table "reviews", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "reviewable_type", null: false
    t.bigint "reviewable_id", null: false
    t.string "title"
    t.text "body"
    t.decimal "rating", precision: 3, scale: 2
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["reviewable_type", "reviewable_id"], name: "index_reviews_on_reviewable"
    t.index ["reviewable_type", "reviewable_id"], name: "index_reviews_on_reviewable_with_body", where: "(body IS NOT NULL)"
    t.index ["user_id", "created_at"], name: "index_reviews_on_user_id_and_created_at"
    t.index ["user_id", "reviewable_type", "reviewable_id"], name: "index_reviews_on_user_and_reviewable", unique: true
    t.check_constraint "body IS NULL OR length(btrim(body, ' \t\n\r\f\v'::text)) > 0", name: "reviews_body_not_blank"
    t.check_constraint "rating > 0::numeric AND rating <= 5::numeric", name: "reviews_rating_range"
    t.check_constraint "rating IS NOT NULL OR body IS NOT NULL", name: "reviews_rating_or_body"
  end

  create_table "saved_searches", force: :cascade do |t|
    t.string "type", null: false
    t.bigint "user_id", null: false
    t.string "name"
    t.text "description"
    t.jsonb "criteria", null: false
    t.boolean "public", default: false, null: false
    t.datetime "last_executed_at"
    t.integer "result_count"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["public"], name: "index_saved_searches_on_public", where: "(public = true)"
    t.index ["type", "user_id"], name: "index_saved_searches_on_type_and_user_id"
    t.index ["user_id"], name: "index_saved_searches_on_user_id"
  end

  create_table "search_index_requests", force: :cascade do |t|
    t.string "parent_type", null: false
    t.bigint "parent_id", null: false
    t.integer "action", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["action"], name: "index_search_index_requests_on_action"
    t.index ["created_at"], name: "index_search_index_requests_on_created_at"
    t.index ["parent_type", "parent_id"], name: "index_search_index_requests_on_parent"
    t.index ["parent_type", "parent_id"], name: "index_search_index_requests_on_parent_type_and_parent_id"
  end

  create_table "sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "user_agent"
    t.string "ip_address"
    t.datetime "last_active_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "token_digest"
    t.integer "client", default: 0, null: false
    t.index ["token_digest"], name: "index_sessions_on_token_digest", unique: true, where: "(token_digest IS NOT NULL)"
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "stripe_events", force: :cascade do |t|
    t.string "stripe_event_id", null: false
    t.string "event_type", null: false
    t.jsonb "payload", null: false
    t.boolean "livemode", null: false
    t.string "api_version"
    t.string "stripe_customer_id"
    t.integer "status", default: 0, null: false
    t.datetime "stripe_created_at", null: false
    t.datetime "processed_at"
    t.integer "attempts", default: 0, null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["status", "created_at"], name: "index_stripe_events_on_status_and_created_at"
    t.index ["stripe_customer_id"], name: "index_stripe_events_on_stripe_customer_id"
    t.index ["stripe_event_id"], name: "index_stripe_events_on_stripe_event_id", unique: true
  end

  create_table "user_list_items", force: :cascade do |t|
    t.bigint "user_list_id", null: false
    t.string "listable_type", null: false
    t.bigint "listable_id", null: false
    t.integer "position", null: false
    t.date "completed_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["listable_type", "listable_id"], name: "index_user_list_items_on_listable"
    t.index ["user_list_id", "completed_on"], name: "index_user_list_items_on_user_list_id_and_completed_on"
    t.index ["user_list_id", "listable_type", "listable_id"], name: "index_user_list_items_on_list_and_listable_unique", unique: true
    t.index ["user_list_id", "position"], name: "index_user_list_items_on_user_list_id_and_position"
    t.index ["user_list_id"], name: "index_user_list_items_on_user_list_id"
  end

  create_table "user_lists", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "type", null: false
    t.string "name", null: false
    t.text "description"
    t.integer "list_type", null: false
    t.integer "view_mode", default: 2, null: false
    t.boolean "public", default: false, null: false
    t.integer "position"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "manually_ordered", default: false, null: false
    t.index ["public"], name: "index_user_lists_on_public", where: "(public = true)"
    t.index ["user_id", "type"], name: "index_user_lists_on_user_id_and_type"
    t.index ["user_id"], name: "index_user_lists_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "auth_uid"
    t.jsonb "auth_data"
    t.string "email"
    t.string "display_name"
    t.string "name"
    t.string "photo_url"
    t.string "original_signup_domain"
    t.integer "role", default: 0, null: false
    t.integer "external_provider"
    t.boolean "email_verified", default: false, null: false
    t.datetime "last_sign_in_at"
    t.integer "sign_in_count"
    t.text "provider_data"
    t.string "stripe_customer_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "confirmed_at"
    t.string "confirmation_token"
    t.datetime "confirmation_sent_at"
    t.string "external_provider_uid"
    t.boolean "legacy_migrated"
    t.text "legacy_v1_data"
    t.integer "account_kind", default: 0, null: false
    t.index "lower((email)::text)", name: "index_users_on_lower_email", unique: true
    t.index ["auth_uid"], name: "index_users_on_auth_uid"
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", unique: true
    t.index ["confirmed_at"], name: "index_users_on_confirmed_at"
    t.index ["external_provider", "external_provider_uid"], name: "index_users_on_external_provider_and_uid"
    t.index ["external_provider"], name: "index_users_on_external_provider"
    t.index ["stripe_customer_id"], name: "index_users_on_stripe_customer_id"
  end

  create_table "workflow_dependencies", force: :cascade do |t|
    t.bigint "step_id", null: false
    t.bigint "prerequisite_step_id", null: false
    t.integer "kind", default: 0, null: false
    t.datetime "satisfied_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["prerequisite_step_id"], name: "index_workflow_dependencies_on_prerequisite_step_id"
    t.index ["prerequisite_step_id"], name: "index_workflow_dependencies_open_on_prerequisite_step_id", where: "(satisfied_at IS NULL)"
    t.index ["step_id", "prerequisite_step_id"], name: "index_workflow_dependencies_on_step_and_prerequisite", unique: true
  end

  create_table "workflow_runs", force: :cascade do |t|
    t.string "workflow", null: false
    t.integer "definition_version", null: false
    t.string "enrichable_type", null: false
    t.bigint "enrichable_id", null: false
    t.integer "status", default: 0, null: false
    t.jsonb "options", default: {}, null: false
    t.string "initiated_by", null: false
    t.bigint "parent_run_id"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.text "error_summary"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["enrichable_type", "enrichable_id"], name: "index_workflow_runs_on_enrichable"
    t.index ["parent_run_id"], name: "index_workflow_runs_on_parent_run_id"
    t.index ["status"], name: "index_workflow_runs_on_status"
    t.index ["workflow", "enrichable_type", "enrichable_id"], name: "index_workflow_runs_one_active", unique: true, where: "(status = 0)"
  end

  create_table "workflow_steps", force: :cascade do |t|
    t.bigint "workflow_run_id", null: false
    t.string "key", null: false
    t.integer "state", default: 0, null: false
    t.string "outcome"
    t.datetime "released_at"
    t.datetime "run_after"
    t.integer "attempts", default: 0, null: false
    t.integer "max_attempts", default: 3, null: false
    t.string "lease_token"
    t.integer "lease_seconds", null: false
    t.datetime "lease_expires_at"
    t.datetime "dispatched_at"
    t.integer "dispatch_count", default: 0, null: false
    t.string "queue", null: false
    t.jsonb "result", default: {}, null: false
    t.text "error"
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["state", "dispatched_at"], name: "index_workflow_steps_on_state_and_dispatched_at"
    t.index ["state", "lease_expires_at"], name: "index_workflow_steps_on_state_and_lease_expires_at"
    t.index ["state", "run_after"], name: "index_workflow_steps_on_state_and_run_after"
    t.index ["workflow_run_id", "key"], name: "index_workflow_steps_on_workflow_run_id_and_key", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "ai_chats", "users"
  add_foreign_key "alternate_titles", "ai_chats", on_delete: :nullify
  add_foreign_key "alternate_titles", "users", column: "decided_by_user_id", on_delete: :nullify
  add_foreign_key "api_tokens", "users"
  add_foreign_key "books_author_countries", "books_authors", column: "author_id"
  add_foreign_key "books_author_countries", "books_countries", column: "country_id"
  add_foreign_key "books_author_duplicate_checks", "ai_chats", on_delete: :nullify
  add_foreign_key "books_author_duplicate_checks", "books_authors", column: "author_id", on_delete: :cascade
  add_foreign_key "books_author_relationships", "books_authors", column: "from_author_id"
  add_foreign_key "books_author_relationships", "books_authors", column: "to_author_id"
  add_foreign_key "books_book_authors", "books_authors", column: "author_id"
  add_foreign_key "books_book_authors", "books_books", column: "book_id"
  add_foreign_key "books_book_countries", "books_books", column: "book_id"
  add_foreign_key "books_book_countries", "books_countries", column: "country_id"
  add_foreign_key "books_book_relationships", "books_books", column: "book_id"
  add_foreign_key "books_book_relationships", "books_books", column: "related_book_id"
  add_foreign_key "books_book_submissions", "books_books", column: "book_id", on_delete: :nullify
  add_foreign_key "books_book_submissions", "list_items", on_delete: :nullify
  add_foreign_key "books_book_submissions", "lists", on_delete: :nullify
  add_foreign_key "books_book_submissions", "match_decisions", on_delete: :nullify
  add_foreign_key "books_book_submissions", "user_list_items", on_delete: :nullify
  add_foreign_key "books_book_submissions", "user_lists", on_delete: :nullify
  add_foreign_key "books_book_submissions", "users", column: "claimed_by_id", on_delete: :nullify
  add_foreign_key "books_book_submissions", "users", column: "reviewed_by_id", on_delete: :nullify
  add_foreign_key "books_book_submissions", "users", on_delete: :nullify
  add_foreign_key "books_books", "books_editions", column: "default_edition_id", on_delete: :nullify
  add_foreign_key "books_books", "languages", column: "original_language_id"
  add_foreign_key "books_credits", "books_authors", column: "author_id"
  add_foreign_key "books_edition_candidates", "books_books", column: "book_id", on_delete: :cascade
  add_foreign_key "books_editions", "books_books", column: "book_id"
  add_foreign_key "books_editions", "languages"
  add_foreign_key "books_goodreads_editions", "books_books", column: "book_id", on_delete: :nullify
  add_foreign_key "books_goodreads_editions", "books_goodreads_imports", column: "pending_import_id", on_delete: :nullify
  add_foreign_key "books_goodreads_editions", "match_decisions", on_delete: :nullify
  add_foreign_key "books_goodreads_import_records", "books_goodreads_imports", column: "import_id", on_delete: :cascade
  add_foreign_key "books_goodreads_import_rows", "books_goodreads_editions", column: "goodreads_edition_id"
  add_foreign_key "books_goodreads_import_rows", "books_goodreads_imports", column: "import_id", on_delete: :cascade
  add_foreign_key "books_goodreads_imports", "users"
  add_foreign_key "books_goodreads_imports", "users", column: "reviewed_by_id"
  add_foreign_key "books_identifier_rejections", "books_books", column: "book_id"
  add_foreign_key "books_identifier_rejections", "users", column: "rejected_by_id"
  add_foreign_key "books_merge_snapshots", "users", column: "merged_by_id", on_delete: :nullify
  add_foreign_key "books_merge_snapshots", "users", column: "undone_by_id", on_delete: :nullify
  add_foreign_key "books_profiles", "users"
  add_foreign_key "books_publisher_listings", "books_publisher_titles", column: "publisher_title_id", on_delete: :nullify
  add_foreign_key "books_reading_goals", "users"
  add_foreign_key "books_rebuild_book_surveys", "books_books", column: "book_id", on_delete: :cascade
  add_foreign_key "books_series", "books_books", column: "representative_book_id", on_delete: :nullify
  add_foreign_key "books_series", "books_series", column: "merged_into_id", on_delete: :nullify
  add_foreign_key "books_series_books", "books_books", column: "book_id"
  add_foreign_key "books_series_books", "books_series", column: "series_id"
  add_foreign_key "books_verification_findings", "books_books", column: "book_id", on_delete: :cascade
  add_foreign_key "books_verification_findings", "books_books", column: "other_book_id", on_delete: :cascade
  add_foreign_key "books_verification_findings", "books_verifications", column: "verification_id", on_delete: :cascade
  add_foreign_key "books_verifications", "books_books", column: "book_id", on_delete: :cascade
  add_foreign_key "books_verifications", "books_books", column: "pair_book_id", on_delete: :nullify
  add_foreign_key "categories", "categories", column: "merged_into_id"
  add_foreign_key "categories", "categories", column: "parent_id"
  add_foreign_key "category_cleanup_decisions", "ai_chats"
  add_foreign_key "category_cleanup_decisions", "categories"
  add_foreign_key "category_cleanup_decisions", "categories", column: "target_category_id"
  add_foreign_key "category_items", "categories"
  add_foreign_key "cleared_fields", "users", column: "cleared_by_id", on_delete: :nullify
  add_foreign_key "contact_messages", "users"
  add_foreign_key "correction_fields", "corrections"
  add_foreign_key "corrections", "users"
  add_foreign_key "corrections", "users", column: "claimed_by_id"
  add_foreign_key "corrections", "users", column: "resolved_by_id"
  add_foreign_key "csv_exports", "ranking_configurations"
  add_foreign_key "domain_roles", "users"
  add_foreign_key "donations", "users"
  add_foreign_key "duplicate_candidates", "match_decisions", on_delete: :nullify
  add_foreign_key "duplicate_candidates", "users", column: "claimed_by_id", on_delete: :nullify
  add_foreign_key "duplicate_candidates", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "enrichment_requests", "enrichments", on_delete: :nullify
  add_foreign_key "enrichment_requests", "users", column: "claimed_by_id", on_delete: :nullify
  add_foreign_key "enrichment_requests", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "enrichments", "ai_chats", on_delete: :nullify
  add_foreign_key "enrichments", "match_decisions", on_delete: :nullify
  add_foreign_key "enrichments", "workflow_steps", on_delete: :nullify
  add_foreign_key "external_links", "users", column: "submitted_by_id"
  add_foreign_key "games_game_companies", "games_companies", column: "company_id"
  add_foreign_key "games_game_companies", "games_games", column: "game_id"
  add_foreign_key "games_game_platforms", "games_games", column: "game_id"
  add_foreign_key "games_game_platforms", "games_platforms", column: "platform_id"
  add_foreign_key "games_games", "games_games", column: "parent_game_id"
  add_foreign_key "games_games", "games_series", column: "series_id"
  add_foreign_key "human_set_fields", "users", column: "set_by_id", on_delete: :nullify
  add_foreign_key "list_audits", "lists"
  add_foreign_key "list_audits", "users", on_delete: :nullify
  add_foreign_key "list_items", "lists"
  add_foreign_key "list_penalties", "lists"
  add_foreign_key "list_penalties", "penalties"
  add_foreign_key "lists", "users", column: "claimed_by_id"
  add_foreign_key "lists", "users", column: "submitted_by_id"
  add_foreign_key "match_decisions", "ai_chats", on_delete: :nullify
  add_foreign_key "match_decisions", "users", column: "claimed_by_id", on_delete: :nullify
  add_foreign_key "match_decisions", "users", column: "reviewed_by_id", on_delete: :nullify
  add_foreign_key "memberships", "users"
  add_foreign_key "memberships", "users", column: "granted_by_id"
  add_foreign_key "movies_credits", "movies_people", column: "person_id"
  add_foreign_key "movies_releases", "movies_movies", column: "movie_id"
  add_foreign_key "music_album_artists", "music_albums", column: "album_id"
  add_foreign_key "music_album_artists", "music_artists", column: "artist_id"
  add_foreign_key "music_credits", "music_artists", column: "artist_id"
  add_foreign_key "music_memberships", "music_artists", column: "artist_id"
  add_foreign_key "music_memberships", "music_artists", column: "member_id"
  add_foreign_key "music_releases", "music_albums", column: "album_id"
  add_foreign_key "music_song_artists", "music_artists", column: "artist_id"
  add_foreign_key "music_song_artists", "music_songs", column: "song_id"
  add_foreign_key "music_song_relationships", "music_releases", column: "source_release_id"
  add_foreign_key "music_song_relationships", "music_songs", column: "related_song_id"
  add_foreign_key "music_song_relationships", "music_songs", column: "song_id"
  add_foreign_key "music_tracks", "music_releases", column: "release_id"
  add_foreign_key "music_tracks", "music_songs", column: "song_id"
  add_foreign_key "news_post_topics", "news_posts"
  add_foreign_key "news_post_topics", "news_topics"
  add_foreign_key "news_posts", "users"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_grants", "oauth_connections", column: "connection_id"
  add_foreign_key "oauth_access_grants", "users", column: "resource_owner_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "oauth_connections", column: "connection_id"
  add_foreign_key "oauth_access_tokens", "users", column: "resource_owner_id"
  add_foreign_key "oauth_connections", "oauth_applications"
  add_foreign_key "oauth_connections", "users"
  add_foreign_key "penalties", "users"
  add_foreign_key "penalty_applications", "penalties"
  add_foreign_key "penalty_applications", "ranking_configurations"
  add_foreign_key "ranked_items", "ranking_configurations"
  add_foreign_key "ranked_lists", "ranking_configurations"
  add_foreign_key "ranking_archives", "ranking_configurations", on_delete: :nullify
  add_foreign_key "ranking_configurations", "lists", column: "primary_mapped_list_id"
  add_foreign_key "ranking_configurations", "lists", column: "secondary_mapped_list_id"
  add_foreign_key "ranking_configurations", "ranking_configurations", column: "inherited_from_id"
  add_foreign_key "ranking_configurations", "users"
  add_foreign_key "recommendation_configs", "users"
  add_foreign_key "recommendation_item_neighbors", "recommendation_models"
  add_foreign_key "reviews", "users"
  add_foreign_key "saved_searches", "users"
  add_foreign_key "sessions", "users"
  add_foreign_key "user_list_items", "user_lists"
  add_foreign_key "user_lists", "users"
  add_foreign_key "workflow_dependencies", "workflow_steps", column: "prerequisite_step_id", on_delete: :cascade
  add_foreign_key "workflow_dependencies", "workflow_steps", column: "step_id", on_delete: :cascade
  add_foreign_key "workflow_runs", "workflow_runs", column: "parent_run_id", on_delete: :nullify
  add_foreign_key "workflow_steps", "workflow_runs"
end
