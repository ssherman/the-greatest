# frozen_string_literal: true

# Daily: refreshes books_books.user_list_users_count.
class Books::UserListCountsJob
  include Sidekiq::Job

  sidekiq_options queue: :low

  def perform
    Services::Books::UserListCounts.call
  end
end
