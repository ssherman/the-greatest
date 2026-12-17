# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET  /api/v1/admin/duplicate_candidates         -- the queue; status and item_type filter; pairs naming a
        #                                                    book the re-import is emptying are hidden unless include_rebuilding;
        #                                                    pairs waiting for a person are under status=needs_human
        # POST /api/v1/admin/duplicate_candidates/claims  -- {limit, item_type}: lease a batch of pairs to settle
        # GET  /api/v1/admin/duplicate_candidates/:id     -- one pair with detail, any status
        # POST /api/v1/admin/duplicate_candidates/:id/skip -- {reason, lease_token}: hand it to a person
        # POST /api/v1/admin/duplicate_candidates/:id/merge   -- keep target_id, PERMANENTLY delete the pair's other record
        # POST /api/v1/admin/duplicate_candidates/:id/dismiss -- mark the pair not a duplicate
        #
        # The same pairs the admin queue page shows, scoped to the books domain.
        # Root-anchor every ::Books:: reference in this namespace.
        class DuplicateCandidatesController < BaseController
          include ::Api::V1::Admin::StrictIds
          include MergeFlow
          include LeasedQueue

          require_scopes index: "books:admin:read", show: "books:admin:read",
            merge: "books:admin:merge", dismiss: "books:admin:write",
            claim: "books:admin:write", skip: "books:admin:write"

          ITEM_TYPES = {"book" => "Books::Book", "author" => "Books::Author"}.freeze
          # needs_human is not a column value: it is a pending pair the agents handed to a person.
          NEEDS_HUMAN = "needs_human"
          STATUSES = (::DuplicateCandidate.statuses.keys + [NEEDS_HUMAN]).freeze
          NOTE_LIMIT = 1000
          CLOSED_STATES = {"merged" => "merged", "not_duplicate" => "dismissed"}.freeze
          REBUILT = ::Services::DuplicateCandidates::BeingRebuilt
          CHANGED_PAIR = "These records are not this pair's (it changed after another merge); nothing was changed. Get the pair again."
          # Per item type: the model, its policy and the merge response's record shape.
          KINDS = {
            "Books::Book" => {model: ::Books::Book, policy: ::Books::BookPolicy, resource: :book_merge_resource},
            "Books::Author" => {model: ::Books::Author, policy: ::Books::AuthorPolicy, resource: :author_merge_resource}
          }.freeze

          def index
            status = enum_param!(:status, STATUSES) || "pending"
            item_type = enum_param!(:item_type, ITEM_TYPES.keys)
            include_rebuilding = enum_param!(:include_rebuilding, %w[true false]) == "true"
            # id is the tiebreaker: a bulk raise stamps many pairs with one created_at.
            pairs = status_scope(status).includes(:resolved_by).newest_first.order(id: :desc)
            pairs = pairs.where(item_type: ITEM_TYPES.fetch(item_type)) if item_type
            # A record the Goodreads re-import is emptying cannot be judged yet (Services::DuplicateCandidates::BeingRebuilt).
            # A person can still be handed such a pair, so the needs_human list shows them all.
            show_all = include_rebuilding || status == NEEDS_HUMAN
            hidden = show_all ? 0 : REBUILT.only(pairs).count
            pairs = REBUILT.exclude(pairs) unless show_all

            render_page(pairs, path: "/api/v1/admin/duplicate_candidates",
              query: {status: status, item_type: item_type, include_rebuilding: include_rebuilding || nil}.compact,
              meta: {hidden_being_rebuilt: hidden}) do |rows|
              loaded = ::Services::DuplicateCandidates::PairRecords.call(rows)
              rebuilt = rebuilt_ids(rows)
              rows.map do |pair|
                DuplicateCandidateResource.new(pair, records: loaded.records, summaries: loaded.summaries, being_rebuilt: rebuilt).to_h
              end
            end
          end

          def claim
            item_type = enum_param!(:item_type, ITEM_TYPES.keys)
            limit = claim_limit
            user = current_principal.user
            return unless may_change_books?(user)

            result = ::Services::DuplicateCandidates::Queue.claim(user: user, domain: :books, limit: limit,
              item_type: item_type && ITEM_TYPES.fetch(item_type))
            return render_failure(result) unless result.success?

            data = result.data
            loaded = ::Services::DuplicateCandidates::PairRecords.call(data[:items])
            Rails.logger.info("event=api_admin_duplicate_claim claimed=#{data[:items].size} user_id=#{user.id} token_id=#{current_principal.token.id}")
            render json: {
              data: data[:items].map { |pair| DuplicateCandidateResource.new(pair, records: loaded.records, summaries: loaded.summaries).to_h },
              meta: {lease_token: data[:lease_token], lease_expires_at: data[:lease_expires_at], remaining: data[:remaining]}
            }
          end

          def show
            pair = find_pair
            return if performed?

            loaded = ::Services::DuplicateCandidates::PairRecords.call([pair])
            render json: {data: DuplicateCandidateResource.new(pair, records: loaded.records,
              summaries: loaded.summaries, being_rebuilt: rebuilt_ids([pair]), detail: true).to_h}
          end

          def merge
            target_id = parse_id(params.require(:target_id))
            return render_problem(::Api::Problem.new(:invalid_parameter, detail: "target_id must be a positive integer")) if target_id.nil?

            source_id = parse_id(params.require(:source_id))
            return render_problem(::Api::Problem.new(:invalid_parameter, detail: "source_id must be a positive integer")) if source_id.nil?

            note = text_param!(:note, required: false, max_length: NOTE_LIMIT)
            lease_token = lease_token_param
            dry_run = ActiveModel::Type::Boolean.new.cast(params[:dry_run]) || false
            pair = find_pair
            return if performed?

            # A merge elsewhere re-keys pending pairs in place (same pair id), so
            # the ids the agent judged must still be exactly this pair's ids, or
            # the other side would be a record it never saw.
            #
            # Checked without a lock, unlike dismiss: the mergers refuse to run inside
            # a transaction, so no row lock can span the check and the merge. The check
            # runs before the dry run too, so a stale lease learns it is stale there.
            ids_match = source_id != target_id && [source_id, target_id].minmax == [pair.item_a_id, pair.item_b_id]
            refusal = write_refusal(pair, lease_token, ids_match)
            return render_failure(refusal) if refusal

            kind = KINDS.fetch(pair.item_type)
            target = kind[:model].find_by(id: target_id)
            source = kind[:model].find_by(id: source_id)
            if target.nil? || source.nil?
              return render_problem(::Api::Problem.new(:unprocessable,
                detail: "One record of this pair no longer exists, so there is nothing to merge. Dismiss the pair or list the queue again."))
            end

            body = perform_merge(source:, target:, dry_run:, model_class: kind[:model], policy_class: kind[:policy],
              resource_for: method(kind[:resource]))
            return unless body

            fresh = ::DuplicateCandidate.find_by(id: pair.id) || pair
            # AdminMerge cannot run inside a transaction (the mergers refuse), so
            # the note is a second write. The merger already marked this very
            # (source, target) pair merged and stamped who and how; update_columns
            # because the merge cannot be undone, so a note must not be able to
            # turn a finished merge into an error.
            fresh.update_columns(resolution_note: note, updated_at: Time.current) if !dry_run && note && fresh.merged?
            outcome = if dry_run then "dry_run"
            elsif fresh.merged? then "succeeded"
            else "pair_not_marked_merged"
            end
            log_pair(action: "merge", outcome: outcome, pair: fresh)
            body[:data][:pair] = pair_hash(fresh.reload)
            render json: body
          end

          def dismiss
            ids = params.require(:record_ids)
            record_ids = (ids.is_a?(Array) && ids.size == 2) ? ids.map { |id| parse_id(id) } : nil
            if record_ids.nil? || record_ids.any?(&:nil?)
              return render_problem(::Api::Problem.new(:invalid_parameter, detail: "record_ids must be an array of exactly two positive integers"))
            end

            note = text_param!(:note, required: false, max_length: NOTE_LIMIT)
            lease_token = lease_token_param
            pair = find_pair
            return if performed?
            return unless may_write_pair?(pair)

            refusal = ::ActiveRecord::Base.transaction do
              pair.lock!
              if (found = write_refusal(pair, lease_token, record_ids.minmax == [pair.item_a_id, pair.item_b_id]))
                found
              else
                pair.update!(status: :not_duplicate, resolved_at: Time.current, resolved_by: current_principal.user,
                  resolved_via: :api, resolution_note: note)
                nil
              end
            end
            return render_failure(refusal) if refusal

            log_pair(action: "dismiss", outcome: "succeeded", pair: pair)
            render json: {data: {pair: pair_hash(pair)}}
          end

          def skip
            lease_token = lease_token_param
            reason = skip_reason_param
            pair = find_pair
            return if performed?
            return unless may_write_pair?(pair)

            result = ::Services::WorkQueue::Handover.skip(row: pair, reason: reason, lease_token: lease_token, via: "api")
            return render_failure(result) unless result.success?

            log_pair(action: "skip", outcome: "succeeded", pair: pair)
            loaded = ::Services::DuplicateCandidates::PairRecords.call([pair])
            render json: {data: DuplicateCandidateResource.new(pair, records: loaded.records,
              summaries: loaded.summaries, being_rebuilt: rebuilt_ids([pair]), detail: true).to_h}
          end

          private

          # The book ids on these pairs that the re-import is emptying.
          def rebuilt_ids(pairs)
            REBUILT.book_ids(pairs.select { |pair| pair.item_type == "Books::Book" }.flat_map { |pair| [pair.item_a_id, pair.item_b_id] }.uniq)
          end

          def domain_scope
            ::DuplicateCandidate.where(item_type: ITEM_TYPES.values)
          end

          def find_pair
            domain_scope.includes(:match_decision, :resolved_by).find_by(id: params[:id]) || render_problem(
              ::Api::Problem.new(:not_found, detail: "No pending or resolved duplicate pair #{params[:id]}; it may have been folded into another pair by a merge. List the queue again.")
            )
          end

          def pair_hash(pair)
            loaded = ::Services::DuplicateCandidates::PairRecords.call([pair])
            DuplicateCandidateResource.new(pair, records: loaded.records, summaries: loaded.summaries).to_h
          end

          # nil when the caller may write to the pair; otherwise a failed Result. In this order, so an
          # agent with a stale lease always hears "conflict": the pair is no longer pending (409), another
          # agent holds it or the token sent does not match (409), the ids are not the pair's (422).
          def write_refusal(pair, lease_token, ids_match)
            unless pair.pending?
              return ::Services::WorkQueue::Lease.failure(:conflict,
                "Pair #{pair.id} is already #{CLOSED_STATES.fetch(pair.status)}: drop it and move on.")
            end
            if (failed = ::Services::WorkQueue::Lease.holder_failure(pair, lease_token, "api", held: pair.held?))
              return failed
            end

            ::Services::WorkQueue::Lease.failure(:invalid, CHANGED_PAIR) unless ids_match
          end

          # Dismissing and skipping need write access to the pair's record type; the pair may
          # name a record that is gone, and the policies never read the record. False after rendering the 403.
          def may_write_pair?(pair)
            kind = KINDS.fetch(pair.item_type)
            return true if kind[:policy].new(current_principal.user, kind[:model].new).update?

            render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change #{pair.item_type.demodulize.downcase}s"))
            false
          end

          # False after rendering the 403.
          def may_change_books?(user)
            return true if ::Books::BookPolicy.new(user, ::Books::Book.new).update?

            render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change books"))
            false
          end

          # The pairs a status lists. needs_human is pending pairs the agents handed to a person;
          # pending is the rest, which an agent could still be given.
          def status_scope(status)
            case status
            when NEEDS_HUMAN then ::Services::DuplicateCandidates::Queue.needing_a_person(:books)
            when "pending" then domain_scope.pending.where(needs_human_at: nil)
            else domain_scope.where(status: status)
            end
          end

          def log_pair(action:, outcome:, pair:)
            Rails.logger.info("event=api_admin_duplicate action=#{action} outcome=#{outcome} pair_id=#{pair.id} " \
              "user_id=#{current_principal.user.id} token_id=#{current_principal.token.id}")
          end
        end
      end
    end
  end
end
