# frozen_string_literal: true

module Services
  module Books
    module Categories
      # Writes the Mapper's resolved categories onto a book by fixed rules, in
      # one transaction under a row lock: (1) snapshot the direct links,
      # (2) on a confident re-judge remove the links the answer names as wrong
      # (`wrong_categories`), (3) the Fiction/Nonfiction
      # type, (4) additions under the per-type caps, (5) reconcile ancestors.
      # A link is never removed for not being picked: the answer lists at most eight
      # subjects, and a book can truly have more. An admin's link is never removed,
      # and a paid answer that calls a link wrong against outside evidence leaves it
      # and reports it in `doubted`. Fiction and Nonfiction are replaced only by a
      # web-researched answer (`type_confidences`, see `settle_type`). Never creates
      # a Category.
      class Apply
        Result = Struct.new(:success?, :data, :errors, keyword_init: true)

        TYPES = %w[genre audience subject location].freeze
        CAPS = {"genre" => 5, "subject" => 8, "location" => 5, "audience" => 1}.freeze
        CONFIDENCE_ORDER = {"high" => 0, "medium" => 1}.freeze
        TYPE_NAMES = ::Books::Book::BOOK_TYPE_CATEGORY_NAMES
        SETTLED_LABELS = {"fiction" => "Fiction", "nonfiction" => "Nonfiction", "poetry" => "Poetry", "religious" => "Religion & Spirituality"}.freeze

        def self.call(book:, dossier:, answer:, resolved:, rejudge:, type_confidences: [])
          new(book: book, dossier: dossier, answer: answer, resolved: resolved, rejudge: rejudge, type_confidences: type_confidences).call
        end

        def initialize(book:, dossier:, answer:, resolved:, rejudge:, type_confidences: [])
          @book = book
          @dossier = dossier
          @answer = (answer || {}).deep_stringify_keys
          @resolved = resolved || []
          @rejudge = rejudge
          @type_confidences = type_confidences
          @added = []
          @confirmed = []
          @removed = []
          @doubted = []
          @held_back = []
          @wrote = false
        end

        def call
          type_result = nil
          rejudged = false
          book.with_lock do
            snapshot
            rejudged = rejudge_conditions?
            remove_wrong if rejudged
            type_result = apply_type
            add_resolved
            ::Categories::AncestorReconciler.call(item_ids: [book.id]) if @wrote
          end
          Result.new(success?: true, errors: [], data: {added: @added, confirmed: @confirmed, removed: @removed, doubted: @doubted,
                                                        held_back: @held_back, type: type_result, rejudged: rejudged})
        end

        private

        attr_reader :book, :dossier, :answer, :resolved

        def support = (@support ||= Support.new(dossier))

        def type_category?(category) = category.genre? && TYPE_NAMES.include?(category.name)

        # Direct links of the four types, Fiction and Nonfiction aside.
        def snapshot
          @links = book.category_items.direct.includes(:category).select do |link|
            TYPES.include?(link.category.category_type) && !type_category?(link.category)
          end
          @counts = @links.group_by { |link| link.category.category_type }.transform_values(&:size)
          @counts.default = 0
        end

        def rejudge_conditions?
          @rejudge && answer["recognized"] == true && answer["confidence"] == "high" && (researched? || dossier.external?)
        end

        # The answer came from a web search for this book.
        def researched? = @type_confidences.any?

        def picked_ids
          @picked_ids ||= resolved.flat_map do |entry|
            ids = [entry[:category].id]
            ids += entry[:category].ancestors.map(&:id) if entry[:category].location?
            ids
          end.to_set
        end

        def remove_wrong
          by_id = @links.index_by(&:category_id)
          Array(answer["wrong_categories"]).each do |entry|
            next unless entry.is_a?(Hash) && (link = by_id[entry["id"]])

            category = link.category
            next if link.destroyed? || link.source_admin? || picked_ids.include?(category.id)

            note = {id: category.id, name: category.name, type: category.category_type, source: link.source, reason: entry["reason"]}
            if entry["confidence"].to_s.strip.downcase != "high" || (!researched? && support.supported?(category))
              @doubted << note
              next
            end

            link.destroy!
            @wrote = true
            @counts[category.category_type] -= 1
            @removed << note
          end
        end

        def apply_type
          value = answer.dig("book_type", "value").to_s
          confidence = answer.dig("book_type", "confidence")
          return settle_type(value, confidence) if SETTLED_LABELS.key?(value) && @type_confidences.include?(confidence)

          held = held_type
          result = {judged: value.presence, confidence: confidence, held: held, applied: false}
          wanted = value.capitalize
          return result.merge(reason: "no_type") unless TYPE_NAMES.include?(wanted)
          return result.merge(reason: "type_conflict") if held && held != wanted
          return result.merge(reason: "held") if held == wanted
          return result.merge(reason: "not_high") unless confidence == "high"
          return result.merge(reason: "book_facts_disagrees") if facts_type && facts_type != wanted

          category = ::Books::Category.find_by(name: wanted, category_type: "genre", deleted: false)
          return result.merge(reason: "no_type") unless category

          book.category_items.create!(category: category, source: :ai)
          @wrote = true
          result.merge(applied: true, reason: "applied")
        end

        # Makes the researched type the book's only one: the wrong label goes, the
        # right one is added. A book of poems holds Poetry and neither type, and a sacred
        # text holds Religion & Spirituality and neither type.
        def settle_type(value, confidence)
          wanted = SETTLED_LABELS.fetch(value)
          links = book.category_items.includes(:category).select { |link| type_category?(link.category) }
          wrong = links.reject { |link| link.category.name == wanted }
          category = ::Books::Category.find_by(name: wanted, category_type: "genre", deleted: false)
          result = {judged: value, confidence: confidence, held: links.map { |link| link.category.name }.join(", ").presence}
          return result.merge(applied: false, reason: "no_type") unless category

          wrong.each(&:destroy!)
          missing = !book.category_items.exists?(category_id: category.id)
          if missing
            book.category_items.create!(category: category, source: :ai)
            @counts["genre"] += 1 unless type_category?(category)
          end
          changed = wrong.any? || missing
          @wrote ||= changed
          result.merge(applied: changed, reason: changed ? "settled" : "confirmed", removed: wrong.map { |link| link.category.name })
        end

        def held_type
          book.category_items.includes(:category).map { |link| link.category.name if type_category?(link.category) }.compact.first
        end

        def facts_type
          raw = dossier.book_facts.is_a?(Hash) ? dossier.book_facts["book_type"] : nil
          raw = raw["value"] if raw.is_a?(Hash)
          raw.to_s.capitalize.presence_in(TYPE_NAMES)
        end

        def add_resolved
          seen = Set.new
          ordered = resolved.each_with_index.sort_by { |entry, index| [CONFIDENCE_ORDER.fetch(entry[:confidence], 2), index] }.map(&:first)
          ordered.each do |entry|
            category = entry[:category]
            next unless seen.add?(category.id)

            add_entry(entry, category)
          end
        end

        def add_entry(entry, category)
          type = category.category_type
          return hold(entry, category, "low_confidence") unless CONFIDENCE_ORDER.key?(entry[:confidence])

          existing = book.category_items.find_by(category_id: category.id)
          # A medium pick needs the looser, addition-only support (held, prose, shelf names);
          # removals still use the stricter supported?.
          sources = (entry[:confidence] == "medium") ? support.addition_sources(category, held: existing.present?) : support.sources_for(category)
          return hold(entry, category, "unsupported_medium") if entry[:confidence] == "medium" && sources.empty?

          if existing
            return unless existing.source_legacy? || existing.source_inherited?

            from = existing.source
            return hold(entry, category, "cap") if from == "inherited" && @counts[type] >= CAPS.fetch(type)

            existing.update!(source: :ai)
            @counts[type] += 1 if from == "inherited"
            @wrote = true
            @confirmed << {id: category.id, name: category.name, type: type, from: from}
          elsif @counts[type] < CAPS.fetch(type)
            book.category_items.create!(category: category, source: :ai)
            @counts[type] += 1
            @wrote = true
            @added << {id: category.id, name: category.name, type: type, confidence: entry[:confidence], support: sources}
          else
            hold(entry, category, "cap")
          end
        end

        def hold(entry, category, reason)
          @held_back << {id: category.id, name: category.name, type: category.category_type, confidence: entry[:confidence], reason: reason}
        end
      end
    end
  end
end
