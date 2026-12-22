# frozen_string_literal: true

namespace :books do
  namespace :corrections do
    desc "Print notes that name a catalogue problem, one JSON object per line (read-only; redirect to backlog.jsonl)"
    task findings_backlog: :environment do
      Services::Corrections::FindingsBacklog.each_line { |line| puts JSON.generate(line) }
    end

    desc "Print the prompt that triages the findings backlog"
    task findings_backlog_prompt: :environment do
      puts Services::AgentPrompts.for_findings_backlog
    end
  end
end
