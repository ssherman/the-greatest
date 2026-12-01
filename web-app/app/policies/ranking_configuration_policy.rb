# frozen_string_literal: true

# Ownership policy for the /my/rankings surface. Separate from the admin
# Books::RankingConfigurationPolicy (domain roles, bulk actions): the question
# here is "does this user own this row", and neither admins nor domain
# editors get that answer for someone else's configuration.
#
# Pundit's default policy for a Books::RankingConfiguration record IS the
# admin one, so every authorize call must pass
# policy_class: RankingConfigurationPolicy explicitly.
#
# Membership rule: creating and tuning (edit, update, refresh, manage_lists)
# need a granting membership; viewing, un-sharing (update_details), state and
# deleting stay with the owner even after a membership lapses.
class RankingConfigurationPolicy < ApplicationPolicy
  def index? = user.present?
  def create? = user.present? && member?
  def new? = create?
  def show? = owner?
  def update? = owner? && member?
  def edit? = update?
  def update_details? = owner?
  def destroy? = owner?
  def refresh? = update?
  def state? = owner?
  def manage_lists? = update?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user

      scope.where(user: user)
    end
  end

  private

  def member?
    return @member if defined?(@member)

    @member = user.present? && user.member?
  end

  def owner? = user.present? && record.respond_to?(:user_id) && record.user_id == user.id
end
