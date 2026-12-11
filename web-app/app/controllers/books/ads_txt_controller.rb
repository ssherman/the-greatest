# Served from a route inside the books DomainConstraint rather than from
# public/, because every domain serves public/ and ads.txt must exist on the
# books host only.
class Books::AdsTxtController < ApplicationController
  def show
    publisher = Rails.application.config.x.books_ads.client.delete_prefix("ca-")
    expires_in 1.day, public: true
    render plain: "google.com, #{publisher}, DIRECT, f08c47fec0942fa0\n"
  end
end
