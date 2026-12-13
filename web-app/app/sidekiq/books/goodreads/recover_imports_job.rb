# frozen_string_literal: true

# Every 10 minutes (config/schedule.yml): recovers member Goodreads imports a
# deploy, a crash or a lost wake-up left stuck
# (Services::Books::GoodreadsImports::RecoverImports). The next run is the
# retry.
class Books::Goodreads::RecoverImportsJob
  include Sidekiq::Job

  sidekiq_options queue: :default, retry: 0

  def perform
    ::Services::Books::GoodreadsImports::RecoverImports.call
  end
end
