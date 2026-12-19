module Books
  class Author
    class Merger
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      # The survivor's own non-blank value always wins; these are only filled when it
      # has none. `kind` and `exclude_from_rankings` are deliberately absent. `kind`
      # is NOT NULL with a default, so it is never blank -- and folding a pseudonym
      # into a person must not turn the person into a pseudonym. `exclude_from_rankings`
      # is a NOT NULL boolean defaulting to false, and `false.present?` is false, so
      # including it here would let a source's `true` silently overwrite a survivor's
      # `false` and drop the survivor out of the rankings.
      # When descriptions-subsystem step D7 drops books_authors.description (see
      # docs/superpowers/specs/2026-07-27-descriptions-subsystem-design.md), remove
      # :description from this list or fill_blank_fields raises inside the transaction.
      BLANK_FILLABLE = %i[sort_name birth_year death_year gender description].freeze

      # 1,000 rows x 4 columns is 4,000 bind parameters per statement, comfortably
      # under PostgreSQL's 65,535 cap even for an author with tens of thousands of
      # books.
      REINDEX_BATCH_SIZE = 1000

      attr_reader :source_author, :target_author, :stats, :affected_book_ids, :affected_ranking_configurations, :snapshot

      def self.call(source:, target:, defer_rankings: false)
        new(source: source, target: target, defer_rankings: defer_rankings).call
      end

      # defer_rankings: a bulk caller (the Goodreads replay's apply step) merges
      # many authors in one run and queues the author ranking recalculation once
      # at the end instead of once per merge.
      def initialize(source:, target:, defer_rankings: false)
        @source_author = source
        @target_author = target
        @defer_rankings = defer_rankings
        @source_author_id = source.id
        @stats = {}
        @affected_book_ids = []
        @affected_ranking_configurations = []
        @transaction_body_completed = false
      end

      # Must not be called from inside a caller-supplied transaction.
      # ActiveRecord::Base.transaction joins an already-open transaction rather than
      # nesting one, so the block below would close without committing and
      # run_post_commit_steps would fire perform_async / write the SearchIndexRequest
      # before the real commit -- if the outer transaction then rolled back, a
      # Sidekiq job would wake up describing a merge that never happened.
      def call
        if source_author.id == target_author.id
          return Result.new(
            success?: false,
            data: nil,
            errors: ["Cannot merge an author with itself"]
          )
        end

        ActiveRecord::Base.transaction do
          lock_authors
          recorder.start
          collect_affected_ranking_configurations
          merge_all_associations
          reconcile_scalars
          target_author.save! if target_author.changed?
          resolve_duplicate_candidates
          record_redirect
          destroy_source_author
          @snapshot = recorder.finish(affected_ranking_configuration_ids: @affected_ranking_configurations)
          @transaction_body_completed = true
        end

        run_post_commit_steps

        Result.new(success?: true, data: target_author, errors: [])
      rescue ActiveRecord::RecordInvalid => error
        result_for_raised(error, error.message)
      rescue ActiveRecord::RecordNotUnique => error
        result_for_raised(error, "Constraint violation: #{error.message}")
      rescue => error
        result_for_raised(error, error.message)
      end

      private

      # Locks both rows FOR UPDATE before anything moves. Without it two admins
      # merging the same duplicate can both pass the guards above, and the loser's
      # destroy! silently affects zero rows -- books_authors has no lock_version, so
      # Rails never checks the affected count -- reporting a completed merge that
      # moved nothing. Ascending id order is what stops two merges with swapped
      # source and target from deadlocking each other.
      def lock_authors
        [source_author, target_author].sort_by(&:id).each(&:lock!)
      end

      # SearchIndexable's after_commit callbacks -- the target's save! and the
      # source's destroy! -- fire as the transaction block exits, which is AFTER the
      # commit, and Rails propagates anything they raise out of that block straight
      # into the rescues above. Reporting success?: false there would tell the admin
      # a merge failed when the source is already permanently deleted, and their
      # retry would then fail with "not found". So a raise arriving after a
      # successful commit is treated as post-commit fallout, exactly like a failure
      # inside run_post_commit_steps.
      #
      # Both halves of merge_committed? are load-bearing. The flag alone would
      # misread a COMMIT that itself failed (a deferred constraint) as success. The
      # missing row alone would misread a merge that never started because a
      # concurrent merge had already consumed the source -- which is precisely what
      # lock_authors raises on.
      def result_for_raised(error, message)
        return Result.new(success?: false, data: nil, errors: [message]) unless merge_committed?

        Rails.logger.error(
          "Books::Author::Merger: merge of #{@source_author_id} into #{target_author.id} " \
          "committed, but a commit callback failed: #{error.class}: #{error.message}"
        )
        @stats[:post_commit_error] = error.message
        Result.new(success?: true, data: target_author, errors: [])
      end

      def merge_committed?
        @transaction_body_completed && !::Books::Author.exists?(@source_author_id)
      end

      def merge_all_associations
        merge_identifiers
        merge_external_links
        merge_ai_chats
        merge_enrichments
        merge_enrichment_requests
        merge_decision_subjects
        merge_images
        merge_category_items
        merge_author_countries
        merge_descriptions
        merge_book_authors
        merge_credits
        merge_author_relationships
        merge_inverse_author_relationships
      end

      # Collected BEFORE any write: the source's ranked rows disappear with it.
      # Recalculation after an author merge is one argument-less job, not a set of
      # per-configuration ones, so these ids are not used to schedule it. They are
      # collected for the snapshot: undo re-ranks the configurations the merge touched.
      def collect_affected_ranking_configurations
        @affected_ranking_configurations = RankedItem
          .where(item_type: "Books::Author", item_id: [source_author.id, target_author.id])
          .distinct.pluck(:ranking_configuration_id)
      end

      def merge_identifiers
        count = 0
        source_author.identifiers.find_each do |identifier|
          existing = target_author.identifiers.find_by(
            identifier_type: identifier.identifier_type,
            value: identifier.value
          )

          # Two rows for one value: the survivor takes the more trusted source
          # (identifier provenance spec, section 1).
          if existing
            if trust_rank(identifier) > trust_rank(existing)
              existing.update!(source: identifier.source)
            end
            identifier.destroy!
          else
            identifier.update!(identifiable_id: target_author.id)
            count += 1
          end
        end
        @stats[:identifiers] = count
      end

      # Identifier.trust_rank, except that an admin-source Wikidata or VIAF row
      # outranks every other source: an admin set it as authoritative and the
      # resolvers treat it so, so the merge must not drop that. Other types keep
      # the global ranking (verified open_library/worldcat rows still win).
      ADMIN_AUTHORITATIVE_TYPES = %w[books_author_wikidata_qid books_author_viaf].freeze

      def trust_rank(identifier)
        if identifier.source.to_s == "admin" && ADMIN_AUTHORITATIVE_TYPES.include?(identifier.identifier_type.to_s)
          return 4
        end

        ::Identifier.trust_rank(identifier.source)
      end

      def merge_external_links
        @stats[:external_links] = source_author.external_links.update_all(parent_id: target_author.id)
      end

      def merge_ai_chats
        @stats[:ai_chats] = source_author.ai_chats.update_all(parent_id: target_author.id)
      end

      def merge_enrichments
        @stats[:enrichments] = source_author.enrichments.update_all(enrichable_id: target_author.id)
      end

      def merge_enrichment_requests
        @stats[:enrichment_requests] = ::Services::EnrichmentQueue::CarryOver.call(source: source_author, target: target_author).data[:moved]
      end

      # Wikidata decisions name the author as their subject (record is nil), so
      # RecordMerge#repoint_decisions, which follows record_id, never reaches
      # them. Left behind they would point at a deleted author, or, after a
      # re-migration re-creates preserved ids, at the wrong one.
      def merge_decision_subjects
        @stats[:decision_subjects] = ::MatchDecision
          .where(subject_type: "Books::Author", subject_id: source_author.id)
          .update_all(subject_id: target_author.id, updated_at: Time.current)
      end

      def merge_images
        has_target_primary = target_author.primary_image.present?
        count = 0

        source_author.images.find_each do |image|
          image.update!(
            parent_id: target_author.id,
            primary: has_target_primary ? false : image.primary
          )
          count += 1
        end

        @stats[:images] = count
      end

      def merge_category_items
        count = 0
        source_author.category_items.find_each do |category_item|
          target_author.category_items.find_or_create_by!(category_id: category_item.category_id)
          count += 1
        end
        @stats[:category_items] = count
      end

      def merge_author_countries
        count = 0
        source_author.author_countries.find_each do |author_country|
          target_author.author_countries.find_or_create_by!(country_id: author_country.country_id)
          count += 1
        end
        @stats[:author_countries] = count
      end

      # Two unique indexes apply: one on
      # (describable, kind, locale, source, source_name) with nulls_not_distinct,
      # and a partial one allowing a single rank=1 row per (describable, kind, locale).
      def merge_descriptions
        preferred_keys = target_author.descriptions.select(&:preferred?)
          .map { |description| [description.kind, description.locale] }
          .to_set
        count = 0

        source_author.descriptions.find_each do |description|
          collides = target_author.descriptions.exists?(
            kind: description.kind,
            locale: description.locale,
            source: description.source,
            source_name: description.source_name
          )

          if collides
            description.destroy!
            next
          end

          attrs = {describable_id: target_author.id}
          if description.preferred? &&
              preferred_keys.include?([description.kind, description.locale])
            attrs[:rank] = :normal
          end

          description.update!(attrs)
          count += 1
        end
        @stats[:descriptions] = count
      end

      # Collected BEFORE any write: once the links are repointed there is no way to
      # tell which books changed authorship, and a book whose duplicate link was
      # *dropped* changed too -- it used to carry both authors and now carries one.
      #
      # delete_all/update_all rather than per-record destroy!/update!, for two
      # reasons. Books::BookAuthor has its own after_commit reindex hook that would
      # fire once per row and duplicate the batched fan-out run_post_commit_steps
      # already performs; and a prolific author can carry thousands of links, which
      # is a row-at-a-time query storm inside the merge transaction. The colliding
      # rows are deleted first, so the (book_id, author_id) unique index is never at
      # risk even though update_all skips the model's uniqueness validation.
      #
      # A subquery, not a plucked id list: this codebase has already hit
      # PostgreSQL's 65,535 bind-parameter cap with a large IN.
      #
      # `position` is not renumbered. It is scoped to the book, which does not
      # change, so every moved row keeps a valid position; a dropped duplicate can
      # leave a gap in one book's sequence, which is cosmetic.
      def merge_book_authors
        @affected_book_ids = source_author.book_ids

        dropped = ::Books::BookAuthor
          .where(author_id: source_author.id)
          .where(book_id: ::Books::BookAuthor.where(author_id: target_author.id).select(:book_id))
          .delete_all

        moved = ::Books::BookAuthor
          .where(author_id: source_author.id)
          .update_all(author_id: target_author.id)

        @stats[:book_authors] = moved
        @stats[:book_authors_dropped] = dropped
      end

      # books_credits has NO unique index, so the dedup key -- creditable + role --
      # is enforced here or not at all. Two rows crediting the same person as
      # translator of the same edition is exactly the duplicate a merge is supposed
      # to remove, and nothing downstream would reject it.
      def merge_credits
        count = 0
        source_author.credits.find_each do |credit|
          collides = target_author.credits.exists?(
            creditable_type: credit.creditable_type,
            creditable_id: credit.creditable_id,
            role: credit.role
          )

          if collides
            credit.destroy!
          else
            credit.update!(author_id: target_author.id)
            count += 1
          end
        end
        @stats[:credits] = count
      end

      # Repoints from_author_id. Two rows must be dropped instead: one that already
      # points AT the target (repointing it makes the survivor relate to itself,
      # which no_self_reference rejects and the whole merge would roll back on), and
      # one the target already holds, which the (from, to, relation_type) unique
      # index would reject.
      def merge_author_relationships
        count = 0
        source_author.author_relationships.find_each do |relationship|
          if relationship.to_author_id == target_author.id
            relationship.destroy!
            next
          end

          collides = ::Books::AuthorRelationship.exists?(
            from_author_id: target_author.id,
            to_author_id: relationship.to_author_id,
            relation_type: relationship.relation_type
          )

          if collides
            relationship.destroy!
          else
            relationship.update!(from_author_id: target_author.id)
            count += 1
          end
        end
        @stats[:author_relationships] = count
      end

      # The mirror image: repoints to_author_id, with the same two drops. Direction
      # is meaningful (A is a pseudonym of B is not B is a pseudonym of A), so a
      # relationship that survives in one direction is not a duplicate of one in the
      # other and both are kept.
      def merge_inverse_author_relationships
        count = 0
        source_author.inverse_author_relationships.find_each do |relationship|
          if relationship.from_author_id == target_author.id
            relationship.destroy!
            next
          end

          collides = ::Books::AuthorRelationship.exists?(
            from_author_id: relationship.from_author_id,
            to_author_id: target_author.id,
            relation_type: relationship.relation_type
          )

          if collides
            relationship.destroy!
          else
            relationship.update!(to_author_id: target_author.id)
            count += 1
          end
        end
        @stats[:inverse_author_relationships] = count
      end

      def reconcile_scalars
        fill_blank_fields
        absorb_alternate_names
        reconcile_provisional
        merge_cleared_fields
      end

      # A human's clear is a promise that the field stays blank. The source's row
      # follows it to the survivor only when the survivor's field is still blank
      # (after the blank-fill above, so a value the merge just filled wins); a
      # survivor with a value, or with a row of its own, drops it. Runs before
      # the source is destroyed, so no row outlives its record.
      def merge_cleared_fields
        @stats[:cleared_fields] = ::ClearedField.carry_over(source: source_author, target: target_author)
      end

      # The merged author is provisional only if both halves were. Folding a real
      # author into an unapproved import must not hide the real one.
      def reconcile_provisional
        target_author.provisional = false unless source_author.provisional?
      end

      def fill_blank_fields
        filled = []

        cleared = target_author.cleared_fields.pluck(:field_name)
        BLANK_FILLABLE.each do |field|
          next if target_author.public_send(field).present?
          # The survivor's own clear wins over a value the source holds.
          next if cleared.include?(field.to_s)

          value = source_author.public_send(field)
          next if value.blank?

          target_author.public_send(:"#{field}=", value)
          filled << field
        end

        @stats[:filled_fields] = filled
      end

      # Absorbing the duplicate's name is often the whole point of the merge: folding
      # "J.R.R. Tolkien" into "J. R. R. Tolkien" should leave the deleted spelling
      # findable. alternate_names is GIN-indexed and feeds as_indexed_json, so the
      # search index picks this up on the target's reindex.
      def absorb_alternate_names
        existing = Array(target_author.alternate_names)
        incoming = ([source_author.name] + Array(source_author.alternate_names))
          .map { |value| value.to_s.strip }
          .compact_blank

        merged = (existing + incoming).uniq - [target_author.name]
        return if merged == existing

        @stats[:alternate_names_added] = merged - existing
        target_author.alternate_names = merged
      end

      # The merge is committed by this point. Reindexing and ranking recalculation
      # are follow-up work: if they fail, the merge still happened, so a failure
      # here must not be reported as a failed merge. `success?` means "the merge
      # committed", and that is what the admin UI reports.
      def run_post_commit_steps
        reindex_target_author
        reindex_affected_books
        schedule_ranking_recalculation unless @defer_rankings
      rescue => error
        Rails.logger.error(
          "Books::Author::Merger: merge of #{source_author.id} into #{target_author.id} " \
          "committed, but post-commit follow-up failed: #{error.class}: #{error.message}"
        )
        @stats[:post_commit_error] = error.message
      end

      # SearchIndexable already respects this flag on its own callbacks; the merger
      # matches it rather than writing requests during a bulk migration.
      def reindex_target_author
        return if Services::BooksMigration.search_indexing_suppressed?

        SearchIndexRequest.create!(parent: target_author, action: :index_item)
      end

      # Books must be reindexed explicitly. Books::Book#as_indexed_json embeds
      # author_names and author_ids, but Books::Author#queue_books_for_reindexing
      # fires only on a *name* change and only for the source's books, which are
      # about to be reassigned -- and merge_book_authors uses bulk operations that
      # skip Books::BookAuthor's own reindex callback. So the fan-out lives here,
      # over the ids collected before the repoint.
      def reindex_affected_books
        return if Services::BooksMigration.search_indexing_suppressed?
        return if affected_book_ids.blank?

        now = Time.current
        affected_book_ids.each_slice(REINDEX_BATCH_SIZE) do |batch|
          rows = batch.map do |book_id|
            {
              parent_type: "Books::Book",
              parent_id: book_id,
              action: SearchIndexRequest.actions[:index_item],
              created_at: now,
              updated_at: now
            }
          end
          SearchIndexRequest.insert_all(rows)
        end
      end

      # Author rankings derive from book rankings rather than from lists, so
      # there are no per-configuration ids to collect: the one configuration to
      # refresh is the authors primary. RequestRefresh claims it, so a burst of
      # author merges queues one run. Post-commit: perform_in writes to Redis,
      # which a rollback cannot undo.
      def schedule_ranking_recalculation
        authors = ::Books::Authors::RankingConfiguration.default_primary
        ::Services::RankingConfigurations::RequestRefresh.call(config: authors, delay: 5.minutes) if authors
      end

      # The (source, target) pair on duplicate_candidates becomes merged, other
      # pending pairs naming the source re-key onto the target, and
      # match_decisions that named the source now name the target. Inside the
      # transaction so a rollback undoes it with the rest.
      def resolve_duplicate_candidates
        ::Services::DuplicateCandidates::RecordMerge.call(item_type: "Books::Author", source_id: @source_author_id, target_id: target_author.id)
      end

      # Before the destroy, so the after_destroy delete row that follows finds this
      # one and leaves it. Inside the transaction, so a rollback takes it too.
      def record_redirect
        ::Services::BooksMigration::RedirectRecorder.merged(item_type: "Books::Author", from_id: @source_author_id, to_id: target_author.id)
      end

      def destroy_source_author
        source_author.destroy!
      end

      def recorder
        @recorder ||= Services::Books::MergeSnapshots::Recorder.new(
          item_type: "Books::Author", source_id: @source_author_id, target_id: target_author.id
        )
      end
    end
  end
end
