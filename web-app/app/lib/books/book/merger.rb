module Books
  class Book
    class Merger
      Result = Struct.new(:success?, :data, :errors, keyword_init: true)

      # The survivor's own non-blank value always wins; these are only filled when
      # it has none.
      #
      # book_kind is deliberately absent: it is a NOT NULL enum with a default, so
      # it is never blank. amazon_enriched_at is deliberately absent too -- it
      # marks that the Amazon lookup already ran, and the merge hands the survivor
      # a batch of newly absorbed editions Amazon has never seen. Filling a blank
      # stamp would mark the survivor "done" and let the enrichment sweep skip
      # exactly the book that most needs it.
      #
      # When descriptions-subsystem step D7 drops books_books.description, remove
      # :description from this list or fill_blank_fields raises inside the
      # transaction.
      BLANK_FILLABLE = %i[
        subtitle sort_title book_length page_range word_count
        description original_language_id default_edition_id
      ].freeze

      # Text that belongs to one title in one language. A source under another title is usually a translation
      # merged into the English book, and its subtitle or description ("Einheitsübersetzung", "Finde dein
      # perfektes Match") would be wrong there, so these fill only from a source with the same title.
      TITLE_BOUND = %i[subtitle sort_title description].freeze

      attr_reader :source_book, :target_book, :stats, :affected_ranking_configurations, :snapshot

      def self.call(source:, target:, defer_rankings: false, precondition: nil)
        new(source: source, target: target, defer_rankings: defer_rankings, precondition: precondition).call
      end

      # defer_rankings: a bulk caller (the Goodreads replay's apply step) merges
      # many books in one run and queues each ranking recalculation and the
      # favorites rebuild once at the end, from affected_ranking_configurations,
      # instead of once per merge.
      # precondition: an optional callable, given (source, target) right after
      # both rows are locked and inside the transaction. A String it returns is
      # the reason the merge must not go ahead: nothing is changed and the
      # result is a failure whose data is {precondition: true}. A caller that
      # decided on stale reads (a reviewer racing another) uses it to decide
      # again under the lock.
      def initialize(source:, target:, defer_rankings: false, precondition: nil)
        @precondition = precondition
        @source_book = source
        @target_book = target
        @defer_rankings = defer_rankings
        @source_book_id = source.id
        # Every count in @stats means "transferred/affected by this merge" --
        # rows that ended up moved, updated, or newly linked onto the target --
        # never merely "seen". A row dropped because the target already had an
        # equivalent does not count. Nothing consumes these stats today; keep
        # them consistent so a future consumer doesn't have to guess per key.
        @stats = {}
        @affected_ranking_configurations = []
        @reading_goal_cached_urls = []
        @transaction_body_completed = false
      end

      # Must not be called from inside a caller-supplied transaction.
      # ActiveRecord::Base.transaction joins an already-open transaction rather
      # than nesting one, so the block below would close without committing and
      # run_post_commit_steps would fire perform_async before the real commit --
      # if the outer transaction then rolled back, a Sidekiq job would wake up
      # describing a merge that never happened.
      def call
        if source_book.id == target_book.id
          return Result.new(
            success?: false,
            data: nil,
            errors: ["Cannot merge a book with itself"]
          )
        end

        ActiveRecord::Base.transaction do
          lock_books
          @precondition_failure = @precondition&.call(source_book, target_book)
          raise ActiveRecord::Rollback if @precondition_failure

          recorder.start
          collect_affected_ranking_configurations
          merge_all_associations
          reconcile_scalars
          close_submissions
          target_book.save! if target_book.changed?
          resolve_duplicate_candidates
          record_redirect
          destroy_source_book
          @snapshot = recorder.finish(affected_ranking_configuration_ids: @affected_ranking_configurations)
          @transaction_body_completed = true
        end

        if @precondition_failure
          return Result.new(success?: false, data: {precondition: true}, errors: [@precondition_failure])
        end

        run_post_commit_steps

        Result.new(success?: true, data: target_book, errors: [])
      rescue ActiveRecord::RecordInvalid => error
        result_for_raised(error, error.message)
      rescue ActiveRecord::RecordNotUnique => error
        result_for_raised(error, "Constraint violation: #{error.message}")
      rescue => error
        result_for_raised(error, error.message)
      end

      private

      # Locks both rows FOR UPDATE before anything moves. Without it two admins
      # merging the same duplicate can both pass the guard above, and the loser's
      # destroy! silently affects zero rows -- books_books has no lock_version, so
      # Rails never checks the affected count -- reporting a completed merge that
      # moved nothing. Ascending id order is what stops two merges with swapped
      # source and target from deadlocking each other. Taking the lock here, before
      # reconcile_scalars dirties target_book, also keeps lock!'s
      # no-unsaved-changes requirement satisfied.
      def lock_books
        [source_book, target_book].sort_by(&:id).each(&:lock!)
      end

      # SearchIndexable's after_commit callbacks -- the target's save! and the
      # source's destroy! -- fire as the transaction block exits, which is AFTER
      # the commit, and Rails propagates anything they raise out of that block
      # straight into the rescues above. Reporting success?: false there would tell
      # the admin a merge failed when the source is already permanently deleted,
      # and their retry would then fail with "not found". So a raise arriving after
      # a successful commit is treated as post-commit fallout.
      #
      # Both halves of merge_committed? are load-bearing. The flag alone would
      # misread a COMMIT that itself failed (a deferred constraint) as success. The
      # missing row alone would misread a merge that never started because a
      # concurrent merge had already consumed the source -- which is precisely what
      # lock_books raises on.
      def result_for_raised(error, message)
        return Result.new(success?: false, data: nil, errors: [message]) unless merge_committed?

        Rails.logger.error(
          "Books::Book::Merger: merge of #{@source_book_id} into #{target_book.id} " \
          "committed, but a commit callback failed: #{error.class}: #{error.message}"
        )
        @stats[:post_commit_error] = error.message
        Result.new(success?: true, data: target_book, errors: [])
      end

      def merge_committed?
        @transaction_body_completed && !::Books::Book.exists?(@source_book_id)
      end

      def merge_all_associations
        capture_gate_state
        merge_identifier_rejections
        merge_editions
        merge_goodreads_editions
        merge_external_links
        merge_buy_links
        merge_ai_chats
        merge_enrichments
        merge_enrichment_requests
        merge_images
        merge_identifiers
        merge_book_countries
        merge_series_books
        merge_category_items
        merge_list_items
        capture_reading_goal_cached_urls
        merge_user_list_items
        merge_descriptions
        merge_reviews
        merge_book_relationships
        merge_inverse_book_relationships
        repoint_series_representative
        merge_book_authors
        merge_credits
        merge_submissions
        merge_agent_corrections
      end

      # Corrections die with the source (Correctable's dependent: :destroy) and a
      # reader's "this is a dupe of X" dies with it by design -- the merge is the
      # answer. An agent's unresolved correction is a finding nobody has acted on,
      # so it follows the book to the survivor, with a line in its notes saying
      # where it came from. Leases stay as they are: a session holding one can
      # still resolve the row by id. Resolved and rejected rows are history and
      # are destroyed with the source as before. Undo needs no code: the snapshot
      # holds the row under the source's id, and its walk moves it back.
      def merge_agent_corrections
        moved = ::Correction.where(correctable: source_book, source: :agent).unresolved.to_a
        line = "--- #{Date.current.iso8601} moved from book #{source_book.id} by merge ---"
        moved.each do |correction|
          notes = [correction.notes, line].compact_blank.join("\n")
          # update_columns skips the notes length validation, and folded rows can sit at the
          # cap: an over-long row could never be resolved, rejected or skipped. Keep the
          # notes as they are when the line does not fit.
          notes = correction.notes if notes.length > ::Correction::MAX_NOTES_LENGTH
          correction.update_columns(correctable_id: target_book.id, notes: notes, updated_at: Time.current)
        end
        @stats[:agent_corrections] = moved.size
      end

      # A reader's submission follows the book it was made for. The ids are read
      # before the move, because afterwards the survivor's own rows and the moved
      # ones sit under one book_id. Inside the transaction (and the survivor and
      # source are locked), so a rollback changes nothing here.
      def merge_submissions
        @source_provisional = source_book.provisional?
        @target_provisional = target_book.provisional?
        @moved_submission_ids = source_book.submissions.pluck(:id)
        @own_submission_ids = target_book.submissions.pluck(:id)
        @stats[:submissions] = ::Books::BookSubmission.where(id: @moved_submission_ids).update_all(book_id: target_book.id)
      end

      # After reconcile_scalars, which settles whether the survivor is public. A
      # provisional survivor leaves every row as it was. A public one closes the
      # moved rows as merged (the survivor is where their book went) and, if it
      # only became public through this merge, its own rows as approved. A
      # matched not_needed row shares the fate of a provisional book it sat on,
      # never of a catalog one.
      def close_submissions
        closed = 0
        unless target_book.provisional?
          if @target_provisional
            closed += close_submission_rows(@own_submission_ids, :approved, @target_provisional)
          end
          closed += close_submission_rows(@moved_submission_ids, :merged, @source_provisional)
          closed += mark_moved_approved_rows_merged
        end
        @stats[:submissions_closed] = closed
      end

      # An approved user-added row keeps its created_book flag, so left approved it
      # would make the public survivor look user-added. Only the status changes;
      # who approved it, how, when and on what sources stay. CloseForBook keeps its
      # rule (open rows only), so this is the merger's own write. Rows already on
      # the survivor keep approved.
      def mark_moved_approved_rows_merged
        ::Books::BookSubmission.where(id: @moved_submission_ids, review_status: :approved)
          .update_all(review_status: ::Books::BookSubmission.review_statuses.fetch("merged"), updated_at: Time.current)
      end

      def close_submission_rows(ids, review_status, include_matched)
        ::Services::Books::BookSubmissions::CloseForBook.call(
          book_ids: [target_book.id], submission_ids: ids, review_status: review_status, include_matched: include_matched
        )
      end

      # books_editions has no unique index on book_id, so there is no collision
      # case. MUST run before destroy_source_book: books_editions.book_id is
      # dependent: :destroy on Books::Book, and default_edition_id is a FK to
      # books_editions with on_delete: :nullify. If an edition were still owned
      # by the source when it's destroyed, the cascade would delete it and
      # nullify default_edition_id on ANY row pointing at it -- including the
      # survivor's, even after save! already committed that value. Relative to
      # reconcile_scalars filling default_edition_id, order doesn't matter: the
      # transaction has exactly one persistence point, target_book.save!, which
      # runs after both merge_all_associations and reconcile_scalars.
      def merge_editions
        @stats[:editions] = source_book.editions.update_all(book_id: target_book.id)
      end

      # Goodreads editions carry no book-scoped uniqueness (their key is the
      # Goodreads id and signature), so they simply follow the book. Without
      # this, dependent: :nullify would unlink them on destroy and every
      # import that names them would re-resolve.
      def merge_goodreads_editions
        @stats[:goodreads_editions] = source_book.goodreads_editions.update_all(book_id: target_book.id)
      end

      def merge_external_links
        @stats[:external_links] = source_book.external_links.update_all(parent_id: target_book.id)
      end

      # One row per (book, store): stores the target lacks move over, the rest
      # are dropped with the source -- except that a source Bookshop.org row's
      # legacy_code is carried onto the target's row when that row has none, and
      # onto its code too when the row is still an unchecked, unpinned, unhidden
      # blank (the legacy-code render rule then shows it). Sync runs after commit.
      def merge_buy_links
        have = target_book.buy_links.pluck(:store)
        carry_legacy_bookshop_code
        @stats[:buy_links] = source_book.buy_links.where.not(store: have).update_all(purchasable_id: target_book.id)
        @stats[:buy_links_dropped] = source_book.buy_links.delete_all
      end

      def carry_legacy_bookshop_code
        source_row = source_book.buy_links.find_by(store: :bookshop_org)
        target_row = target_book.buy_links.find_by(store: :bookshop_org)
        return unless source_row&.legacy_code.present? && target_row && target_row.legacy_code.blank?

        target_row.legacy_code = source_row.legacy_code
        if target_row.code.blank? && target_row.unchecked? && target_row.pinned_code.blank? && !target_row.hidden?
          target_row.code = source_row.legacy_code
          target_row.checked_at = nil
        end
        target_row.save!
      end

      def merge_ai_chats
        @stats[:ai_chats] = source_book.ai_chats.update_all(parent_id: target_book.id)
      end

      def merge_enrichments
        @stats[:enrichments] = source_book.enrichments.update_all(enrichable_id: target_book.id)
      end

      def merge_enrichment_requests
        @stats[:enrichment_requests] = ::Services::EnrichmentQueue::CarryOver.call(source: source_book, target: target_book).data[:moved]
      end

      def merge_images
        has_target_primary = target_book.primary_image.present?
        count = 0

        source_book.images.find_each do |image|
          image.update!(
            parent_id: target_book.id,
            primary: has_target_primary ? false : image.primary
          )
          count += 1
        end

        @stats[:images] = count
      end

      # Runs before any identifier or edition moves, so the Identifier backstop
      # never meets a rejection the merge contradicts. A rejection whose key the
      # other book (or its editions) holds is dropped and reported; the source's
      # remaining rejections move to the survivor. When both rejected the same
      # key the survivor keeps one row, with both notes and both sets of removed
      # rows. Must happen before destroy_source_book,
      # whose dependent: :destroy would otherwise delete them unreported.
      def merge_identifier_rejections
        source_keys = identifier_keys_for(source_book)
        target_keys = identifier_keys_for(target_book)
        dropped = []

        source_book.identifier_rejections.to_a.each do |rejection|
          next unless target_keys.include?([rejection.family, rejection.value])
          dropped << drop_rejection(rejection)
        end
        target_book.identifier_rejections.to_a.each do |rejection|
          next unless source_keys.include?([rejection.family, rejection.value])
          dropped << drop_rejection(rejection)
        end

        moved = 0
        ::Books::IdentifierRejection.where(book_id: source_book.id).find_each do |rejection|
          removed_rows = rows_on_target(rejection.removed_rows)
          existing = ::Books::IdentifierRejection.find_by(book_id: target_book.id, family: rejection.family, value: rejection.value)
          if existing
            note = (existing.note == rejection.note) ? existing.note : "#{existing.note}\n#{rejection.note}"
            existing.update!(note: note, removed_rows: existing.removed_rows + removed_rows)
            rejection.destroy!
          else
            rejection.update!(book_id: target_book.id, removed_rows: removed_rows)
            moved += 1
          end
        end

        # The loaded associations still hold the pre-move rows, and the source's
        # dependent: :destroy would walk that stale target and delete moved rows.
        source_book.identifier_rejections.reset
        target_book.identifier_rejections.reset

        @stats[:identifier_rejections_dropped] = dropped
        @stats[:identifier_rejections_moved] = moved
      end

      # The Goodreads replay merges without reading stats, so the log line is
      # the only trace of a dropped rejection there.
      def drop_rejection(rejection)
        Rails.logger.info "event=identifier_rejection_dropped book_id=#{rejection.book_id} family=#{rejection.family} " \
          "value=#{rejection.value} merged_into=#{target_book.id}"
        rejection.destroy!
        {family: rejection.family, value: rejection.value, from_book_id: rejection.book_id}
      end

      # The source's book-level rows belong on the survivor once the source is
      # gone, or Restore would skip them as "holder no longer exists". Edition
      # rows keep their holder: the editions move with the merge.
      def rows_on_target(rows)
        rows.map do |row|
          next row unless row["holder_type"] == "Books::Book" && row["holder_id"] == source_book.id

          row.merge("holder_id" => target_book.id)
        end
      end

      def identifier_keys_for(book)
        ::Identifier.where(identifiable_type: "Books::Book", identifiable_id: book.id)
          .or(::Identifier.where(identifiable_type: "Books::Edition", identifiable_id: ::Books::Edition.where(book_id: book.id).select(:id)))
          .pluck(:identifier_type, :value)
          .filter_map { |type, value| ::Services::Books::IdentifierRejections::Key.call(type, value) }
          .to_set
      end

      def merge_identifiers
        count = 0
        source_book.identifiers.find_each do |identifier|
          existing = target_book.identifiers.find_by(
            identifier_type: identifier.identifier_type,
            value: identifier.value
          )

          # Two rows for one value: the survivor takes the more trusted source
          # (identifier provenance spec, section 1).
          if existing
            if ::Identifier.trust_rank(identifier.source) > ::Identifier.trust_rank(existing.source)
              existing.update!(source: identifier.source)
            end
            identifier.destroy!
          else
            identifier.update!(identifiable_id: target_book.id)
            count += 1
          end
        end
        @stats[:identifiers] = count
      end

      # destroy!, never delete_all: Books::BookCountry declares
      # counter_cache: :book_count on country, and a raw delete leaves
      # books_countries.book_count overcounting permanently.
      # A book has one origin. A real origin on the target wins and every source
      # link is dropped; otherwise the target's placeholder links (Unknown,
      # Multiple) are dropped and the source's links move across.
      def merge_book_countries
        count = 0
        if target_book.book_countries.joins(:country).merge(::Books::Country.real).exists?
          source_book.book_countries.find_each(&:destroy!)
        elsif source_book.book_countries.exists?
          target_book.book_countries.find_each(&:destroy!)
          source_book.book_countries.find_each do |link|
            link.update!(book_id: target_book.id)
            count += 1
          end
        end
        @stats[:book_countries] = count
      end

      def merge_series_books
        count = 0
        source_book.series_books.find_each do |link|
          if target_book.series_books.exists?(series_id: link.series_id)
            link.destroy!
          else
            link.update!(book_id: target_book.id)
            count += 1
          end
        end
        @stats[:series_books] = count
      end

      # The survivor keeps its own categories. The source fills in only what the
      # survivor lacks: its genres when the survivor has no genre, its subjects when
      # the survivor has no subject, and so on. Copying everything put a junk
      # import's Nonfiction, Memoir and Biography on Frankenstein and made it the #1
      # nonfiction book (December 2026).
      #
      # Fiction/Nonfiction is its own group, so it is never taken from the source when
      # the survivor holds either one. A survivor held as Poetry without either is
      # complete too: a poetry book has no type.
      #
      # Direct links carry their source across, and one on a category the survivor
      # only inherits upgrades that link. Inherited links are not copied, the
      # reconciler rebuilds them from the survivor's direct locations.
      def merge_category_items
        count = 0
        skipped = 0
        disputed = false
        held = target_book.category_items.direct.includes(:category).map { |item| category_group(item.category) }.to_set
        held << :book_type if target_book.category_items.direct.joins(:category).exists?(categories: {name: "Poetry", category_type: :genre})

        source_book.category_items.direct.includes(:category).to_a.each do |category_item|
          existing = target_book.category_items.find_by(category_id: category_item.category_id)
          if existing
            existing.update!(source: category_item.source) if existing.source_inherited?
          elsif held.include?(category_group(category_item.category))
            skipped += 1
            disputed ||= category_group(category_item.category) == :book_type && ::CategoryItem.conflicting_book_type(target_book, category_item.category).present?
          else
            target_book.category_items.create!(category_id: category_item.category_id, source: category_item.source)
            count += 1
            # A duplicate holding both labels gives the survivor one, and the other is a dispute.
            held << :book_type if category_group(category_item.category) == :book_type
          end
        end
        ::Categories::AncestorReconciler.call(item_ids: [target_book.id])
        @stats[:category_items] = count
        @stats[:category_items_skipped] = skipped
        # The two records disagree on Fiction or Nonfiction: one of them is wrong, so it is researched.
        ::Services::Books::Categories::TypeDispute.enqueue(target_book) if disputed
      end

      def category_group(category)
        return :book_type if category.genre? && ::Books::Book::BOOK_TYPE_CATEGORY_NAMES.include?(category.name)

        category.category_type
      end

      def merge_list_items
        count = 0
        source_book.list_items.includes(:list).find_each do |list_item|
          # An auto-generated list's rows belong to the generator, which rewrites
          # them nightly from the underlying user favorites -- and this merge has
          # already moved those. Writing here would raise against the ListItem
          # guard and turn an admin merge into a 500.
          next if list_item.list.auto_generated?

          existing = target_book.list_items.find_by(list_id: list_item.list_id)

          if existing
            existing.update!(verified: true) if list_item.verified? && !existing.verified?
          else
            list_item.update!(listable_id: target_book.id)
            count += 1
          end
        end
        @stats[:list_items] = count
      end

      # Capture the URLs before merge_user_list_items moves or destroys any source
      # memberships. A move changes the rendered book identity without changing
      # the count; a collision can also shrink the final page away entirely.
      def capture_reading_goal_cached_urls
        @reading_goal_cached_urls = source_book.user_list_items
          .joins(:user_list)
          .merge(::Books::UserList.read)
          .includes(user_list: :user)
          .where.not(completed_on: nil)
          .flat_map do |entry|
            entry.user_list.user.books_reading_goals.public_goals
              .where("starts_on <= ? AND ends_on >= ?", entry.completed_on, entry.completed_on)
              .order(:id)
              .flat_map do |goal|
                count = Services::Books::ReadingGoals::ProgressQuery.call(goal: goal).count
                Services::Books::ReadingGoals::CachedUrls.call(goal: goal, count: count)
              end
          end.uniq
      end

      # position is scoped to the user_list, which does not change, so a moved row
      # keeps a valid position.
      def merge_user_list_items
        count = 0
        source_book.user_list_items.find_each do |entry|
          if UserListItem.exists?(user_list_id: entry.user_list_id, listable: target_book)
            entry.destroy!
          else
            entry.update!(listable_id: target_book.id)
            count += 1
          end
        end
        @stats[:user_list_items] = count
      end

      # Two unique indexes apply: one on
      # (describable, kind, locale, source, source_name) with nulls_not_distinct,
      # and a partial one allowing a single rank=1 row per (describable, kind, locale).
      def merge_descriptions
        preferred_keys = target_book.descriptions.select(&:preferred?)
          .map { |description| [description.kind, description.locale] }
          .to_set
        count = 0

        source_book.descriptions.find_each do |description|
          collides = target_book.descriptions.exists?(
            kind: description.kind,
            locale: description.locale,
            source: description.source,
            source_name: description.source_name
          )

          if collides
            description.destroy!
            next
          end

          attrs = {describable_id: target_book.id}
          if description.preferred? &&
              preferred_keys.include?([description.kind, description.locale])
            attrs[:rank] = :normal
          end

          description.update!(attrs)
          count += 1
        end
        @stats[:descriptions] = count
      end

      # Review has an after_commit :recalculate_summary, so a per-record update!
      # would fire N recalculations. delete_all/update_all skip it and the merger
      # recalculates once, explicitly, inside the transaction.
      #
      # A subquery, not a plucked id list: this codebase has already hit
      # PostgreSQL's 65,535 bind-parameter cap with a large IN.
      def merge_reviews
        dropped = Review.where(reviewable: source_book)
          .where(user_id: Review.where(reviewable: target_book).select(:user_id))
          .delete_all

        moved = Review.where(reviewable: source_book)
          .update_all(reviewable_id: target_book.id)

        @stats[:reviews] = moved
        @stats[:reviews_dropped] = dropped

        Services::Reviews::SummaryRecalculator.recalculate("Books::Book", target_book.id)
      end

      # Repoints book_id. Two rows must be dropped instead: one that already points
      # AT the target (repointing it makes the survivor relate to itself, which
      # no_self_reference rejects and the whole merge would roll back on), and one
      # the target already holds, which the (book_id, related_book_id,
      # relation_type) unique index would reject.
      def merge_book_relationships
        count = 0
        source_book.book_relationships.find_each do |relationship|
          if relationship.related_book_id == target_book.id
            relationship.destroy!
            next
          end

          collides = ::Books::BookRelationship.exists?(
            book_id: target_book.id,
            related_book_id: relationship.related_book_id,
            relation_type: relationship.relation_type
          )

          if collides
            relationship.destroy!
          else
            relationship.update!(book_id: target_book.id)
            count += 1
          end
        end
        @stats[:book_relationships] = count
      end

      # The mirror image: repoints related_book_id, with the same two drops.
      # Direction is meaningful, so a relationship that survives in one direction
      # is not a duplicate of one in the other and both are kept.
      def merge_inverse_book_relationships
        count = 0
        source_book.inverse_book_relationships.find_each do |relationship|
          if relationship.book_id == target_book.id
            relationship.destroy!
            next
          end

          collides = ::Books::BookRelationship.exists?(
            book_id: relationship.book_id,
            related_book_id: target_book.id,
            relation_type: relationship.relation_type
          )

          if collides
            relationship.destroy!
          else
            relationship.update!(related_book_id: target_book.id)
            count += 1
          end
        end
        @stats[:inverse_book_relationships] = count
      end

      # An INBOUND foreign key with on_delete: nullify. Books::Book declares no
      # inverse association for it, so it is queried directly -- and if the merger
      # does nothing, source.destroy! silently blanks the series' representative
      # instead of following the merge.
      def repoint_series_representative
        @stats[:series_representative] = ::Books::Series
          .where(representative_book_id: source_book.id)
          .update_all(representative_book_id: target_book.id)
      end

      # Ordering constraint: captured BEFORE any write, so the gate decision and
      # the report of what was not transferred read the same state.
      def capture_gate_state
        @target_had_authors = target_book.book_authors.exists?
        @target_had_credits = target_book.credits.exists?
      end

      # Duplicate books are usually bad imports, and a bad import's book_authors
      # usually point at duplicate AUTHOR rows. Transferring them leaves the
      # survivor showing two rows for the same person -- on the public page, in
      # author_names in the search index, and in author rankings, which derive from
      # an author's books. So the transfer happens only onto a book that has no
      # authors at all. Merging the duplicate AUTHOR first makes this moot, because
      # book_authors then dedupe on author_id automatically.
      #
      # Only a source author the survivor does not already have is reported as
      # not transferred: the same person on both books is the ordinary duplicate,
      # and reporting it made every merge look like it had lost something.
      def merge_book_authors
        @stats[:dropped_authors] = []

        if @target_had_authors
          kept = target_book.book_authors.pluck(:author_id)
          dropped = source_book.book_authors.includes(:author).order(:position).reject { |ba| kept.include?(ba.author_id) }
          @stats[:book_authors] = 0
          @stats[:dropped_authors] = dropped.map { |ba| {id: ba.author_id, name: ba.author.name} }
          @stats[:book_authors_not_transferred] = dropped.size
          return
        end

        moved = 0
        source_book.book_authors.order(:position).each.with_index(1) do |book_author, position|
          book_author.update!(book_id: target_book.id, position: position)
          moved += 1
        end

        @stats[:book_authors] = moved
        @stats[:book_authors_not_transferred] = 0
      end

      # Gated independently of authors: a book can legitimately have authors but no
      # credits, or the reverse. A credit counts as already on the survivor only
      # when the same author holds it in the same role.
      def merge_credits
        @stats[:dropped_credits] = []

        if @target_had_credits
          kept = target_book.credits.pluck(:author_id, :role)
          dropped = source_book.credits.includes(:author).order(:position).reject { |c| kept.include?([c.author_id, c.role]) }
          @stats[:credits] = 0
          @stats[:dropped_credits] = dropped.map { |c| {id: c.author_id, name: c.author.name, role: c.role} }
          @stats[:credits_not_transferred] = dropped.size
          return
        end

        @stats[:credits] = source_book.credits.update_all(creditable_id: target_book.id)
        @stats[:credits_not_transferred] = 0
      end

      def reconcile_scalars
        fill_blank_fields
        reconcile_first_published_year
        absorb_alternate_titles
        reconcile_provisional
        merge_cleared_fields
        merge_human_set_fields
      end

      # A human's clear is a promise that the field stays blank. The source's row
      # follows it to the survivor only when the survivor's field is still blank
      # (after the blank-fill above, so a value the merge just filled wins); a
      # survivor with a value, or with a row of its own, drops it. Runs before
      # the source is destroyed, so no row outlives its record.
      def merge_cleared_fields
        @stats[:cleared_fields] = ::ClearedField.carry_over(source: source_book, target: target_book)
      end

      # A person's set row follows only when the survivor ends with the same value,
      # so this runs last in reconcile_scalars, against final values.
      def merge_human_set_fields
        @stats[:human_set_fields] = ::HumanSetField.carry_over(source: source_book, target: target_book)
      end

      # The merged book is provisional only if both halves were. Folding a real book
      # into an unapproved import must not hide the real one.
      def reconcile_provisional
        target_book.provisional = false unless source_book.provisional?
      end

      # default_edition_id is in BLANK_FILLABLE. Filling it here has no ordering
      # dependency on merge_editions -- the transaction's only persistence point,
      # target_book.save!, runs after both this and merge_all_associations. What
      # merge_editions must precede is destroy_source_book: see the comment on
      # merge_editions for the FK cascade this avoids.
      def fill_blank_fields
        filled = []

        same_title = same_title?
        cleared = target_book.cleared_fields.pluck(:field_name)
        BLANK_FILLABLE.each do |field|
          next if target_book.public_send(field).present?
          # The survivor's own clear wins over a value the source holds.
          next if cleared.include?(field.to_s)
          next if TITLE_BOUND.include?(field) && !same_title

          value = source_book.public_send(field)
          next if value.blank?

          target_book.public_send(:"#{field}=", value)
          filled << field
        end

        @stats[:filled_fields] = filled
      end

      def same_title?
        key = ::Services::Books::Verification::Check.title_key(target_book.title)
        key.present? && key == ::Services::Books::Verification::Check.title_key(source_book.title)
      end

      # The survivor takes the source's earlier year, unless a person decided the
      # survivor's year: a cleared row (left blank on purpose) or a human_set row
      # (set on purpose) both win over the source.
      def reconcile_first_published_year
        source_year = source_book.first_published_year
        return if source_year.blank?
        return if target_book.cleared_fields.exists?(field_name: "first_published_year")
        return if target_book.human_set_fields.exists?(field_name: "first_published_year")

        target_year = target_book.first_published_year
        return if target_year.present? && target_year <= source_year

        target_book.first_published_year = source_year
      end

      # Absorbing the duplicate's title is often the whole point of the merge: the
      # deleted spelling should stay findable. alternate_titles is GIN-indexed and
      # feeds as_indexed_json, so the search index picks this up on the target's
      # post-commit reindex.
      def absorb_alternate_titles
        @stats[:alternate_titles_added] = ::Services::AlternateTitles::Writer.move(
          source: source_book, target: target_book
        )
      end

      # Ordering constraint 1: runs first, before any association is touched. Once
      # source.destroy! cascades its ranked_items there is no way to recover which
      # ranking configurations the source used to belong to.
      def collect_affected_ranking_configurations
        source_configs = RankedItem.where(item_type: "Books::Book", item_id: source_book.id)
          .pluck(:ranking_configuration_id)
        target_configs = RankedItem.where(item_type: "Books::Book", item_id: target_book.id)
          .pluck(:ranking_configuration_id)

        @affected_ranking_configurations = (source_configs + target_configs).uniq
      end

      # The merge is committed by this point. Reindexing, ranking recalculation,
      # generated-list rebuild and cache invalidation are follow-up work: if they
      # fail, the merge still happened, so a failure here must not be reported as a
      # failed merge.
      # `success?` means "the merge committed", and that is what the admin UI
      # reports.
      def run_post_commit_steps
        run_existing_post_commit_steps
        purge_reading_goal_cached_pages
        sync_buy_links
      rescue => error
        record_post_commit_error(error)
      end

      # Cache invalidation remains independently attemptable when one of these
      # pre-existing follow-ups fails after the merge has committed.
      def run_existing_post_commit_steps
        reindex_target_book
        unless @defer_rankings
          schedule_ranking_recalculation
          regenerate_user_favorites_list
        end
      rescue => error
        record_post_commit_error(error)
      end

      # The moved editions may now give the target an Amazon pick it lacked. A
      # buy-link problem must never fail a merge, so this logs and carries on.
      def sync_buy_links
        result = ::Services::Books::BuyLinks::Sync.call(book: target_book)
        return if result.success?

        Rails.logger.error("Books::Book::Merger: buy link sync for book #{target_book.id} failed: #{result.errors.join(", ")}")
      rescue => error
        Rails.logger.error("Books::Book::Merger: buy link sync for book #{target_book.id} raised: #{error.class}: #{error.message}")
      end

      def record_post_commit_error(error)
        Rails.logger.error(
          "Books::Book::Merger: merge of #{@source_book_id} into #{target_book.id} " \
          "committed, but post-commit follow-up failed: #{error.class}: #{error.message}"
        )
        @stats[:post_commit_error] = error.message
      end

      # SearchIndexable already respects this flag on its own callbacks; the merger
      # matches it rather than writing requests during a bulk migration.
      #
      # No fan-out beyond this one request. Author merge reindexes its books
      # because Books::Book#as_indexed_json embeds author_names and author_ids; the
      # converse does not hold, since Books::Author#as_indexed_json carries no book
      # data. Unindexing the source is automatic -- SearchIndexable fires
      # unindex_item on destroy.
      def reindex_target_book
        return if Services::BooksMigration.search_indexing_suppressed?

        SearchIndexRequest.create!(parent: target_book, action: :index_item)
      end

      # Post-commit: perform_in writes to Redis, which a rollback cannot undo.
      # RequestRefresh claims each configuration, so a burst of merges sharing a
      # configuration queues one run for it, not one per merge; the delay lets
      # the burst collect. The run reweighs before it ranks.
      # Author rankings follow: RefreshJob requests them when the books primary lands.
      def schedule_ranking_recalculation
        ::Services::RankingConfigurations::RequestRefresh.call_for_ids(@affected_ranking_configurations, delay: 5.minutes)
      end

      # merge_list_items deliberately skips (rather than repoints) a source row on
      # the auto-generated favorites list, so that row is destroyed along with the
      # source and the generated list falls one item short. Only a full rebuild
      # produces the correct combined score, voter_count and position for the
      # survivor. Queuing it now usually lands before the RefreshJob that
      # schedule_ranking_recalculation requested reads the list, since the first merge
      # in a burst gets the full 5 minutes. A later merge in the same burst can race a
      # run that is already scheduled and may miss it; the next trigger picks it up.
      def regenerate_user_favorites_list
        GenerateUserFavoritesListsJob.perform_async("Books::UserList")
      end

      def purge_reading_goal_cached_pages
        return if @reading_goal_cached_urls.empty?

        ::Books::ReadingGoals::PurgeCachedPagesJob.perform_async("books", @reading_goal_cached_urls)
      end

      # The (source, target) pair on duplicate_candidates becomes merged, other
      # pending pairs naming the source re-key onto the target, and
      # match_decisions that named the source now name the target. Inside the
      # transaction so a rollback undoes it with the rest.
      def resolve_duplicate_candidates
        ::Services::DuplicateCandidates::RecordMerge.call(item_type: "Books::Book", source_id: @source_book_id, target_id: target_book.id)
      end

      # Before the destroy, so the after_destroy delete row that follows finds this
      # one and leaves it. Inside the transaction, so a rollback takes it too.
      def record_redirect
        ::Services::BooksMigration::RedirectRecorder.merged(item_type: "Books::Book", from_id: @source_book_id, to_id: target_book.id)
      end

      def destroy_source_book
        source_book.destroy!
      end

      def recorder
        @recorder ||= Services::Books::MergeSnapshots::Recorder.new(
          item_type: "Books::Book", source_id: @source_book_id, target_id: target_book.id
        )
      end
    end
  end
end
