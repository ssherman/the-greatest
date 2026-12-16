require "test_helper"

class Books::Goodreads::RunImportJobTest < ActiveSupport::TestCase
  Run = ::Services::Books::GoodreadsImports::RunImport

  # A run that holds the import at `number` and is stopped by a deploy.
  def shut_down_run(number)
    Run.any_instance.stubs(:call).raises(::Sidekiq::Shutdown)
    Run.any_instance.stubs(:held_number).returns(number)
  end

  test "runs the import with the number the job carries" do
    import = books_goodreads_imports(:regular_user_import)
    Run.expects(:new).with(import: import, run_number: 7).returns(stub(call: nil))

    Books::Goodreads::RunImportJob.new.perform(import.id, 7)
  end

  test "a job with no number runs the import as it is" do
    import = books_goodreads_imports(:regular_user_import)
    Run.expects(:new).with(import: import, run_number: nil).returns(stub(call: nil))

    Books::Goodreads::RunImportJob.new.perform(import.id)
  end

  test "a deleted import is a no-op" do
    Run.expects(:new).never

    Books::Goodreads::RunImportJob.new.perform(-1)
  end

  test "push carries the import's current number unless the caller names one, and a delay makes it a delayed job" do
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(run_number: 4)
    Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, 4)
    Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, 9)
    Books::Goodreads::RunImportJob.expects(:perform_in).with(60, import.id, 4)

    Books::Goodreads::RunImportJob.push(import.id)
    Books::Goodreads::RunImportJob.push(import.id, run_number: 9)
    Books::Goodreads::RunImportJob.push(import.id, delay: 60)
  end

  %w[parsing resolving writing].each do |status|
    test "a shutdown while #{status} hands the import back as queued, queues a job with the run's number, and re-raises" do
      import = books_goodreads_imports(:regular_user_import)
      import.update_columns(status: ::Books::GoodreadsImport.statuses[status], run_number: 3)
      shut_down_run(3)
      Books::Goodreads::RunImportJob.expects(:perform_async).with(import.id, 3)

      assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id, 2) }
      assert_equal "queued", import.reload.status
    end
  end

  test "a shutdown hands the import back with a retry time already due, so the sweep finds it if the pushed-back job is lost" do
    freeze_time
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(status: ::Books::GoodreadsImport.statuses[:resolving], retry_at: nil, run_number: 3)
    shut_down_run(3)
    Books::Goodreads::RunImportJob.stubs(:perform_async).raises(RuntimeError, "redis down")

    assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id, 2) }
    assert_equal ["queued", Time.current], import.reload.slice(:status, :retry_at).values
  end

  test "a shutdown of a run that no longer holds the import changes nothing and queues nothing" do
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(status: ::Books::GoodreadsImport.statuses[:resolving], run_number: 9)
    shut_down_run(3)
    Books::Goodreads::RunImportJob.expects(:perform_async).never

    assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id, 2) }
    assert_equal "resolving", import.reload.status
  end

  test "a shutdown before the run claimed anything changes nothing" do
    import = books_goodreads_imports(:regular_user_import)
    import.update_columns(status: ::Books::GoodreadsImport.statuses[:resolving], run_number: 3)
    Run.any_instance.stubs(:call).raises(::Sidekiq::Shutdown)
    Books::Goodreads::RunImportJob.expects(:perform_async).never

    assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id, 2) }
    assert_equal "resolving", import.reload.status
  end

  %w[complete failed verifying].each do |status|
    test "a shutdown leaves a #{status} import as it is" do
      import = books_goodreads_imports(:regular_user_import)
      import.update_columns(status: ::Books::GoodreadsImport.statuses[status], run_number: 3)
      shut_down_run(3)
      Books::Goodreads::RunImportJob.expects(:perform_async).never

      assert_raises(::Sidekiq::Shutdown) { Books::Goodreads::RunImportJob.new.perform(import.id, 2) }
      assert_equal status, import.reload.status
    end
  end
end
