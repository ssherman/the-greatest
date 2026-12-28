module Services
  module Corrections
    # Writes an admin's accepted fields onto the record and closes the correction.
    #
    # `accepted` maps field name to the value to WRITE, which is not necessarily the
    # value that was submitted -- the review form lets an admin correct a near-miss
    # in place. A declared field absent from `accepted` is rejected. There is no
    # third outcome: leaving a field pending on a resolved correction would make the
    # queue lie about what is left to do.
    #
    # ::Correction and ::Books are root-anchored -- Services::Books exists, so a bare
    # Books::Book here resolves to Services::Books::Book and raises NameError.
    class Applier
      Lease = ::Services::WorkQueue::Lease
      INTEGER_RANGE = (-2_147_483_648..2_147_483_647)

      # Named so Admin::CorrectionsController's reject/resolve guards can say the
      # same thing this service says. All three write paths refuse a closed
      # (resolved or rejected) correction for the same reason -- a stale show page, from bfcache or a
      # second tab -- and an admin who hits one should not be able to tell which
      # of the three it was by the wording.
      ALREADY_RESOLVED = "This correction has already been resolved or rejected"

      # Raised when an accepted value is blank for a target whose write would
      # no-op on blank. Caught in #call and turned into a normal failure Result,
      # so the admin sees why instead of a false success.
      class BlankNotWritable < StandardError; end

      def self.call(correction:, accepted:, admin:, note: nil, via: "admin_ui", lease_token: nil)
        new(correction: correction, accepted: accepted, admin: admin, note: note, via: via, lease_token: lease_token).call
      end

      def initialize(correction:, accepted:, admin:, note:, via:, lease_token:)
        @correction = correction
        @accepted = normalise(accepted)
        @admin = admin
        @note = note
        @via = Lease.via!(via)
        @lease_token = lease_token
      end

      def call
        ::Correction.transaction do
          # lock! (SELECT ... FOR UPDATE) BEFORE the open-state check, and both inside
          # the transaction. Checking outside it, two admins applying the same
          # correction at once both pass `unresolved?` before either commits: both
          # then write the record and both report success, so the second silently
          # overwrites the first admin's edited values AND their audit fields.
          # The lock makes the second wait and observe the resolved state.
          #
          # Returning from inside the block commits an empty transaction here --
          # nothing has been written at this point -- which is why this is safe.
          # The lock also covers the final write, so it needs no Lease.guard.
          @correction.lock!
          return Lease.failure(:conflict, ALREADY_RESOLVED) unless @correction.unresolved?
          if (failed = Lease.lease_failure(@correction, @lease_token, @via))
            return failed
          end
          if (failed = Lease.note_failure(@note, required: @via == "api"))
            return failed
          end
          if (failed = accepted_failure)
            return failed
          end

          applied = apply_fields
          # Unconditional once anything was accepted: an alternate-titles or description
          # write goes through its own association, which `changed?` would not see.
          @record.save! if applied.any?
          resolve_correction
        end

        Lease.success(@correction.reload)
      rescue BlankNotWritable => e
        Lease.failure(:invalid, e.message)
      rescue ActiveRecord::RecordInvalid => e
        # The record's real validation errors, not legacy's single generic
        # "Failed to apply changes" -- an admin cannot fix what they cannot see.
        Lease::Result.new(success?: false, data: nil,
          errors: e.record.errors.full_messages.map { {code: :invalid, detail: it} })
      end

      private

      def normalise(accepted)
        return {} if accepted.nil?

        accepted.is_a?(Hash) ? accepted.stringify_keys : accepted
      end

      # A key that is not one of this correction's field rows, or a value of the
      # wrong shape, is refused before any write. Without this a typo is silently
      # ignored, and a wrong-typed integer would cast to nil and clear the column.
      def accepted_failure
        return Lease.failure(:invalid, "accepted must be an object") unless @accepted.is_a?(Hash)
        # The record row was removed without callbacks, so there is nothing to write to.
        # Accepting nothing is still fine: the correction just closes.
        return Lease.failure(:invalid, "The corrected record no longer exists") if @correction.correctable.nil? && @accepted.any?

        rows = @correction.correction_fields.index_by(&:field_name)
        @accepted.each do |name, value|
          name = name.to_s
          field = rows[name]
          return Lease.failure(:invalid, "#{name} is not a field of this correction") unless field

          definition = @correction.correctable.class.correctable_fields[name]
          next if definition.nil?
          return Lease.failure(:invalid, "#{name} has the wrong kind of value") unless value_shape_ok?(value, definition.type)
          return Lease.failure(:invalid, "#{name} #{::Services::Books::YearClear::MESSAGE}") if year_clear_refused?(name, value)
        end
        nil
      end

      # Accepting a blank is the other way an agent could blank an old book's year.
      def year_clear_refused?(name, value)
        name == "first_published_year" && value.to_s.strip.empty? && @correction.correctable.is_a?(::Books::Book) &&
          ::Services::Books::YearClear.refused?(book: @correction.correctable, via: @via)
      end

      def value_shape_ok?(value, type)
        case type
        when :string, :text
          value.nil? || (value.is_a?(String) && Lease.clean?(value))
        when :integer
          return true if value.nil?
          return false unless value.is_a?(String) || value.is_a?(Integer)
          return false if value.is_a?(String) && !Lease.clean?(value)

          text = value.to_s.strip
          return true if text.empty?
          # Plain decimal, no leading zeros: Integer("010") is 8 and Integer("0x7E3") is 2019.
          # Bounded to a 4-byte column so an out-of-range value is refused here
          # instead of raising at save!.
          text.match?(/\A-?(0|[1-9]\d*)\z/) && INTEGER_RANGE.cover?(text.to_i)
        when :string_array
          value.is_a?(Array) && value.all? { it.is_a?(String) && Lease.clean?(it) }
        else
          false
        end
      end

      def apply_fields
        @record = @correction.correctable
        applied_names = []

        @correction.correction_fields.each do |field|
          # [] with a nil guard, NOT fetch. insert_all in the legacy migrator
          # bypasses validations, and a declaration removed later (say, dropping
          # word_count) strands already-submitted rows -- fetch would turn both
          # into a KeyError 500 in the admin, on data the admin cannot fix.
          definition = @record&.class&.correctable_fields&.[](field.field_name)

          # Undeclared: checked first and unconditionally, before @accepted is even
          # consulted. field_name_is_declared has no `on:` guard, so a plain
          # update! here would re-validate the very row we are rejecting BECAUSE
          # it is invalid and raise -- reject_field's validate: false is the only
          # thing standing between this branch and that crash.
          if definition.nil?
            reject_field(field)
            next
          end

          unless @accepted.key?(field.field_name)
            field.update!(status: :rejected)
            next
          end

          target = Targets.for(definition.target)
          value = ValueCaster.call(@accepted[field.field_name], type: definition.type)

          # Submission refuses a blank proposal for such a target, but an admin can
          # also edit the proposed value to blank in the review form. Fail loudly
          # rather than write nothing and report success -- see
          # PrimaryDescription#accepts_blank?.
          if value.blank? && !target.accepts_blank?
            raise BlankNotWritable, "#{definition.label} cannot be cleared"
          end

          target.write(@record, field.field_name, value)

          field.update!(status: :applied, new_value: value, applied_at: Time.current)
          applied_names << field.field_name
        end

        # Before save!, so a cleared derived column re-derives in the same write.
        @record.correction_applied(applied_names) if applied_names.any?
        applied_names
      end

      # Only the undeclared-field branch above calls this. validate: false is
      # deliberate there: a stranded row's field_name is exactly what makes
      # CorrectionField#field_name_is_declared fail, so a validating save on this
      # row cannot ever succeed. Every other rejection (declared field the admin
      # didn't accept) goes through the ordinary update! and keeps full validation
      # -- CorrectionField's own validations are defence in depth for the field
      # rows an agent writes through this service, and only this one
      # branch has a reason to bypass them.
      def reject_field(field)
        field.status = :rejected
        field.save!(validate: false)
      end

      def resolve_correction
        @correction.update!(
          {status: :resolved, resolved_by: @admin, resolved_at: Time.current,
           resolution_notes: @note.presence || @correction.resolution_notes}.merge(Lease.released)
        )
      end
    end
  end
end
