# Marks which pages may carry ads. Defaults to false everywhere; a controller
# opts in with `ads_eligible only: :index`. The marker is static per page (the
# page is edge-cached), so nothing here looks at the user.
module AdEligible
  extend ActiveSupport::Concern

  included do
    helper_method :ads_eligible_page?
  end

  class_methods do
    def ads_eligible(**before_action_options)
      before_action(**before_action_options) { @ads_eligible_page = true }
    end
  end

  def ads_eligible_page?
    @ads_eligible_page == true && response.successful?
  end
end
