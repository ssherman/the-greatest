# frozen_string_literal: true

require "test_helper"
require "rake"

class BooksCorrectionsRakeTest < ActiveSupport::TestCase
  setup do
    unless Rake::Task.task_defined?("books:corrections:findings_backlog")
      Rake::Task.define_task(:environment) {} unless Rake::Task.task_defined?(:environment)
      silence_warnings { load Rails.root.join("lib/tasks/books/corrections.rake").to_s }
    end
  end

  test "findings_backlog prints one JSON object per line" do
    request = EnrichmentRequest.create!(enrichable: books_books(:war_and_peace), kind: "books.origin", reason: "missing", note: "Wrong year")
    task = Rake::Task["books:corrections:findings_backlog"]
    task.reenable

    out, = capture_io { task.invoke }

    rows = out.lines.map { |l| JSON.parse(l) }
    assert(rows.any? { |r| r["source"] == "enrichment_requests.note" && r["id"] == request.id })
  end

  test "findings_backlog writes the lines to OUT and prints nothing to stdout" do
    request = EnrichmentRequest.create!(enrichable: books_books(:war_and_peace), kind: "books.origin", reason: "missing", note: "Wrong year")
    task = Rake::Task["books:corrections:findings_backlog"]
    task.reenable
    path = Rails.root.join("tmp", "findings_backlog_test_#{Process.pid}.jsonl").to_s

    begin
      ENV["OUT"] = path
      out, err = capture_io { task.invoke }
      assert_equal "", out
      assert_match(/Wrote \d+ lines to /, err)
      rows = File.readlines(path).map { |l| JSON.parse(l) }
      assert(rows.any? { |r| r["source"] == "enrichment_requests.note" && r["id"] == request.id })
    ensure
      ENV.delete("OUT")
      FileUtils.rm_f(path)
    end
  end

  test "findings_backlog_prompt prints the triage prompt" do
    Services::AgentPrompts.stubs(:for_findings_backlog).returns("the prompt")
    task = Rake::Task["books:corrections:findings_backlog_prompt"]
    task.reenable

    out, = capture_io { task.invoke }

    assert_equal "the prompt\n", out
  end
end
