# frozen_string_literal: true

module Api
  module V1
    module Admin
      module Books
        # GET /api/v1/admin/match_decisions      -- the review queue; entity, outcome, confidence,
        #                                           decided_by, reviewed, verify and subject_id filters
        # GET /api/v1/admin/match_decisions/:id  -- one decision with its query snapshot and candidates
        # POST /api/v1/admin/match_decisions/claims          -- {limit, entity}: lease a batch of decisions to settle
        # POST /api/v1/admin/match_decisions/:id/skip        -- {reason, lease_token}: hand it to a person
        # POST /api/v1/admin/match_decisions/:id/review      -- mark reviewed, with an optional verdict and note
        # POST /api/v1/admin/match_decisions/:id/reject_link -- reject a Wikidata/VIAF link: PERMANENTLY removes
        #                                                      the identifier, reverts what it wrote, re-runs enrichment
        # POST /api/v1/admin/match_decisions/:id/restore_link -- undo a reject_link: confirms the decision and its
        #                                                      siblings, puts the identifier back, re-runs enrichment
        #
        # The same decisions the admin audit page shows, scoped to the books
        # finders in DataImporters::FinderRegistry. Root-anchor every ::Books::
        # reference in this namespace.
        class MatchDecisionsController < BaseController
          include ::Api::V1::Admin::StrictIds
          include LeasedQueue

          require_scopes index: "books:admin:read", show: "books:admin:read",
            review: "books:admin:write", reject_link: "books:admin:merge", restore_link: "books:admin:merge",
            claim: "books:admin:write", skip: "books:admin:write"

          Filter = ::Services::MatchDecisions::Filter
          NOTE_LIMIT = 1000
          VERDICTS = ::MatchDecision.verdicts.keys.freeze

          def index
            filters = {
              entity: enum_param!(:entity, entities.keys),
              outcome: enum_param!(:outcome, Filter::OUTCOMES),
              confidence: enum_param!(:confidence, Filter::CONFIDENCES),
              decided_by: enum_param!(:decided_by, Filter::DECIDED_BY),
              reviewed: enum_param!(:reviewed, Filter::REVIEWED) || "pending",
              verify: enum_param!(:verify, Filter::VERIFY) || "hide",
              subject_id: subject_id_param
            }
            decisions = Filter.call(domain_scope, filters).includes(:record, :subject, :reviewed_by)
              .newest_first.order(id: :desc)

            render_page(decisions, path: "/api/v1/admin/match_decisions", query: filters.compact) do |rows|
              rows.map { |decision| MatchDecisionResource.new(decision).to_h }
            end
          end

          def show
            decision = find_decision
            return if performed?

            summaries = MatchDecisionResource.summaries_for([decision])
            render json: {data: MatchDecisionResource.new(decision, summaries: summaries, detail: true).to_h}
          end

          def claim
            entity = enum_param!(:entity, entities.keys)
            limit = claim_limit
            user = current_principal.user
            return unless may_change_books?(user)

            result = ::Services::MatchDecisions::Queue.claim(user: user, domain: :books, limit: limit, entity: entity)
            return render_failure(result) unless result.success?

            data = result.data
            ::ActiveRecord::Associations::Preloader.new(records: data[:items], associations: [:record, :subject, :reviewed_by]).call
            Rails.logger.info("event=api_admin_match_decision_claim claimed=#{data[:items].size} user_id=#{user.id} token_id=#{current_principal.token.id}")
            render json: {
              data: data[:items].map { |decision| MatchDecisionResource.new(decision).to_h },
              meta: {lease_token: data[:lease_token], lease_expires_at: data[:lease_expires_at], remaining: data[:remaining]}
            }
          end

          def skip
            lease_token = lease_token_param
            reason = skip_reason_param

            decision = find_decision
            return if performed?

            user = current_principal.user
            return unless may_change_books?(user)

            result = ::Services::WorkQueue::Handover.skip(row: decision, reason: reason,
              lease_token: lease_token, via: "api")
            return render_failure(result) unless result.success?

            Rails.logger.info("event=api_admin_match_decision_skip decision_id=#{decision.id} user_id=#{user.id} token_id=#{current_principal.token.id}")
            render_detail(decision)
          end

          def review
            verdict = enum_param!(:verdict, VERDICTS)
            note = text_param!(:note, required: false, max_length: NOTE_LIMIT)
            lease_token = lease_token_param
            decision = find_decision
            return if performed?

            user = current_principal.user
            return unless may_change_books?(user)

            # Checked under the row lock the reject service also takes, so a reject
            # committing meanwhile cannot be overwritten by this verdict.
            refusal = ::ActiveRecord::Base.transaction do
              decision.lock!
              if (found = review_refusal(decision, verdict, lease_token))
                found
              else
                decision.update!(verdict: verdict) if verdict
                decision.review!(by: user, note: note)
                nil
              end
            end
            return render_failure(refusal) if refusal

            render_detail(decision)
          end

          def reject_link
            note = text_param!(:note, required: false, max_length: NOTE_LIMIT)
            lease_token = lease_token_param
            decision = find_decision
            return if performed?

            user = current_principal.user
            author = decision.subject.is_a?(::Books::Author) ? decision.subject : ::Books::Author.new
            unless ::Books::AuthorPolicy.new(user, author).destroy?
              return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not delete authors, so it may not reject their links."))
            end

            entry = ::DataImporters::FinderRegistry.entry(decision.finder)
            unless entry&.rejectable?
              return render_problem(::Api::Problem.new(:unprocessable, detail: "Only a Wikidata or VIAF link decision can be rejected."))
            end

            # Under the row lock `review` takes, so a review committing meanwhile
            # cannot be overwritten. The service's dispatch of the enrichment re-run waits for
            # the outermost commit (Workflows::Dispatcher.after_commit), so nothing starts early.
            # Rendering happens outside the transaction.
            failure = nil
            result = ::ActiveRecord::Base.transaction do
              decision.lock!
              if decision.verdict_rejected?
                failure = ::Services::WorkQueue::Lease.failure(:conflict,
                  "Match decision #{decision.id} is already rejected, so there is nothing left to undo: move on.")
                next nil
              end
              if (failed = ::Services::WorkQueue::Lease.holder_failure(decision, lease_token, "api", held: decision.held?))
                failure = failed
                next nil
              end

              entry.reject_service_class.call(decision: decision, user: user)
            end
            return render_failure(failure) if failure
            unless result.success?
              return render_problem(::Api::Problem.new(:unprocessable, detail: result.errors.to_sentence))
            end

            # The service has stamped who and how; the agent's note rides after its own.
            decision.reload.update!(review_note: "#{decision.review_note} \u2014 #{note}") if note
            rejected = result.data[:decisions]
            Rails.logger.info("event=api_admin_reject_link decision_id=#{decision.id} rejected=#{rejected.map(&:id).join(",")} " \
              "user_id=#{user.id} token_id=#{current_principal.token.id}")
            render json: {data: {
              decision: MatchDecisionResource.new(decision.reload).to_h,
              rejected: rejected.map(&:id),
              reverted: result.data[:reverted],
              descriptions_deprecated: result.data[:descriptions_deprecated]
            }}
          end

          def restore_link
            note = text_param!(:note, required: false, max_length: NOTE_LIMIT)
            decision = find_decision
            return if performed?

            user = current_principal.user
            author = decision.subject.is_a?(::Books::Author) ? decision.subject : ::Books::Author.new
            unless ::Books::AuthorPolicy.new(user, author).destroy?
              return render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not delete authors, so it may not restore their links."))
            end

            unless ::DataImporters::FinderRegistry.entry(decision.finder)&.rejectable?
              return render_problem(::Api::Problem.new(:unprocessable, detail: "Only a Wikidata or VIAF link decision can be restored."))
            end

            result = ::Services::Books::Authors::RestoreExternalLink.call(decision: decision, user: user)
            unless result.success?
              kind = (result.data&.dig(:code) == :conflict) ? :conflict : :unprocessable
              return render_problem(::Api::Problem.new(kind, detail: result.errors.to_sentence))
            end

            decision.reload.update!(review_note: "#{decision.review_note} \u2014 #{note}") if note
            restored = result.data[:decisions]
            Rails.logger.info("event=api_admin_restore_link decision_id=#{decision.id} restored=#{restored.map(&:id).join(",")} " \
              "user_id=#{user.id} token_id=#{current_principal.token.id}")
            render json: {data: {
              decision: MatchDecisionResource.new(decision.reload).to_h,
              restored: restored.map(&:id),
              identifier: IdentifierResource.new(result.data[:identifier]).to_h
            }}
          end

          private

          def link_finder?(decision) = ::DataImporters::FinderRegistry.entry(decision.finder)&.rejectable?

          # nil, or a failed Result: :conflict (a 409) for a decision already reviewed or held by
          # another agent, :invalid (a 422) for a verdict that review may not give.
          def review_refusal(decision, verdict, lease_token)
            if decision.reviewed_at.present?
              ::Services::WorkQueue::Lease.failure(:conflict, "Match decision #{decision.id} is already reviewed: drop it and move on.")
            elsif (failed = ::Services::WorkQueue::Lease.holder_failure(decision, lease_token, "api", held: decision.held?))
              failed
            elsif verdict == "rejected" && decision.matched? && link_finder?(decision)
              ::Services::WorkQueue::Lease.failure(:invalid, "A matched Wikidata or VIAF link cannot be rejected by review: it leaves the identifier and what it wrote in place. Use reject_match_decision_link, which removes them.")
            end
          end

          # Absent or blank is no filter; anything but a positive integer is a 400.
          def subject_id_param
            return nil if params[:subject_id].blank?

            parse_id(params[:subject_id].to_s) || raise(::Api::Page::InvalidParameter, "subject_id must be a positive integer")
          end

          # False after rendering the 403.
          def may_change_books?(user)
            return true if ::Books::BookPolicy.new(user, ::Books::Book.new).update?

            render_problem(::Api::Problem.new(:forbidden, detail: "Your account may not change books"))
            false
          end

          def render_detail(decision)
            decision = find_decision_record(decision.id)
            summaries = MatchDecisionResource.summaries_for([decision])
            render json: {data: MatchDecisionResource.new(decision, summaries: summaries, detail: true).to_h}
          end

          def find_decision_record(id) = domain_scope.includes(:record, :subject, :reviewed_by).find(id)

          # label.parameterize => finder, for this domain's registered finders.
          def entities
            ::DataImporters::FinderRegistry.for_domain(:books).to_h { |entry| [entry.label.parameterize, entry.finder] }
          end

          def domain_scope
            ::MatchDecision.where(finder: ::DataImporters::FinderRegistry.for_domain(:books).map(&:finder))
          end

          def find_decision
            id = parse_id(params[:id])
            domain_scope.includes(:record, :subject, :reviewed_by).find_by(id: id) || render_problem(
              ::Api::Problem.new(:not_found, detail: "No match decision #{params[:id]} in the books queue.")
            )
          end
        end
      end
    end
  end
end
