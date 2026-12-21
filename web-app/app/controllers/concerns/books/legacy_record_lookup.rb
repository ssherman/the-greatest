module Books
  # Finds the record an old-site id names. Merges and deletes leave a row in
  # record_redirects (source -> survivor, or nil when deleted), so an id that is
  # gone is followed to the survivor rather than 404ing; the legacy site's
  # canonical /books/:id and /authors/:id urls are indexed, and a merge must not
  # break them.
  #
  # find_by(id:), never find: Books::Book and Books::Author use friendly_id with
  # :finders, which resolves slugs before primary keys.
  module LegacyRecordLookup
    MAX_HOPS = 10

    private

    def find_legacy!(model, id)
      current = id
      MAX_HOPS.times do
        record = model.find_by(id: current)
        return record if record

        current = RecordRedirect.where(item_type: model.name, from_id: current).pick(:to_id)
        break if current.nil?
      end
      raise ActiveRecord::RecordNotFound, "no live #{model.name} for legacy id #{id}"
    end
  end
end
