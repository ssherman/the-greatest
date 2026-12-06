class Books::MigrateCoverImageJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 5

  # Namespace for the per-book Postgres advisory lock (arbitrary int4 constant).
  ADVISORY_LOCK_NAMESPACE = 0x626b696d # "bkim"

  def perform(book_id, key, filename, content_type)
    book = Books::Book.find_by(id: book_id)
    return unless book
    return if book.images.where(primary: true).exists?

    response = Services::BooksMigration::LegacyR2.client.get_object(
      bucket: Services::BooksMigration::LegacyR2.bucket,
      key: key
    )
    bytes = response.body.read

    # Attach decides under a per-book advisory lock, so concurrent workers for
    # the same book (a migration re-run enqueued before the first fan-out
    # drains) cannot both create a primary Image. Junk bytes are refused there.
    result = Services::Books::Covers::Attach.call(
      target: book,
      source: "legacy_migration",
      io: StringIO.new(bytes),
      content_type: content_type,
      filename: filename,
      metadata: {"legacy_blob_key" => key}
    )
    # Raise so Sidekiq retries a storage failure; a refusal is final.
    raise "cover attach failed for book #{book.id}: #{result.errors.join(", ")}" unless result.success?
  end
end
