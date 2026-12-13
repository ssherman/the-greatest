require "test_helper"

class Books::Goodreads::RunImportJobTest < ActiveSupport::TestCase
  test "runs the import" do
    import = books_goodreads_imports(:regular_user_import)
    ::Services::Books::GoodreadsImports::RunImport.expects(:call).with(import: import)

    Books::Goodreads::RunImportJob.new.perform(import.id)
  end

  test "a deleted import is a no-op" do
    ::Services::Books::GoodreadsImports::RunImport.expects(:call).never

    Books::Goodreads::RunImportJob.new.perform(-1)
  end

  %w[parsing resolving writing].each do |status|
    test "a shutdown while #{status} hands the import back as queued and re-raises" do
      import = books_goodreads_imports(:regular_user_import)
      import.update_columns(status: ::Books::GoodreadsImport.statuses[status])
      ::Services::Books::GoodreadsImports::RunImport.stubs(:call).raises(::Sidekiq::Shutdown)

      assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id) }
      assert_equal "queued", import.reload.status
    end
  end

  %w[complete failed verifying].each do |status|
    test "a shutdown leaves a #{status} import as it is" do
      import = books_goodreads_imports(:regular_user_import)
      import.update_columns(status: ::Books::GoodreadsImport.statuses[status])
      ::Services::Books::GoodreadsImports::RunImport.stubs(:call).raises(::Sidekiq::Shutdown)

      assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id) }
      assert_equal status, import.reload.status
    end
  end
end
