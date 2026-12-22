# frozen_string_literal: true

namespace :books do
  namespace :corrections do
    desc "Print notes that name a catalogue problem, one JSON object per line (read-only); OUT=path writes a file instead, because production logs go to STDOUT"
    task findings_backlog: :environment do
      lines = Services::Corrections::FindingsBacklog.each_line.map { |line| JSON.generate(line) }
      if ENV["OUT"].present?
        File.write(ENV["OUT"], lines.map { |line| "#{line}\n" }.join)
        warn "Wrote #{lines.size} lines to #{ENV["OUT"]}"
      else
        lines.each { |line| puts line }
      end
    end

    desc "Print the prompt that triages the findings backlog"
    task findings_backlog_prompt: :environment do
      puts Services::AgentPrompts.for_findings_backlog
    end
  end
end
