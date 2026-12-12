# frozen_string_literal: true

require "test_helper"

# Keeps docs/manifest.yml in step with the docs it indexes.
#
# The manifest is how agents (Claude Code, Codex) find the doc that explains
# a part of the system: they read one file of summaries instead of guessing
# from filenames. Agents trust it, so a manifest that silently misses a doc
# is worse than no manifest at all. That is why this is a test and not a
# convention.
#
# If this fails, fix docs/manifest.yml, not this test: add the entry for the
# new doc, remove or correct the entry for a renamed or deleted one, keep the
# entries sorted by path, and use only the tags in the manifest's own
# `domains` and `kinds` lists. To add a tag, add it to that list first.
#
# Scope is the top level of the three folders in SCOPE_GLOBS, deliberately
# non-recursive. The archived docs/specs/, docs/superpowers/ and the loose
# files at the root of docs/ are out of scope.
class DocsManifestTest < ActiveSupport::TestCase
  REPO_ROOT = Rails.root.join("..").expand_path
  MANIFEST = REPO_ROOT.join("docs/manifest.yml")
  SCOPE_GLOBS = %w[docs/features/*.md docs/data-quality/*.md docs/guides/*.md].freeze

  test "every doc in scope has a manifest entry" do
    missing = docs_on_disk - manifest_paths

    assert_empty missing,
      "These docs have no entry in docs/manifest.yml. Add one (path, title, summary, " \
      "domains, kind), sorted by path:\n#{bullets(missing)}"
  end

  test "every manifest entry points to a doc in scope" do
    dead = manifest_paths - docs_on_disk

    assert_empty dead,
      "These docs/manifest.yml paths are not a doc in scope (renamed, deleted, or not " \
      "written as a repo-root path like docs/features/x.md). Fix or remove them:\n#{bullets(dead)}"
  end

  test "manifest paths are unique" do
    duplicates = manifest_paths.tally.select { |_, count| count > 1 }.keys

    assert_empty duplicates,
      "These paths appear more than once in docs/manifest.yml; keep one entry each:\n#{bullets(duplicates)}"
  end

  test "manifest entries are sorted by path" do
    assert_equal manifest_paths.sort, manifest_paths,
      "docs/manifest.yml entries must be sorted by path."
  end

  test "every entry has a title and summary" do
    blank = entries.reject { |entry| present_string?(entry["title"]) && present_string?(entry["summary"]) }

    assert_empty blank.map { |entry| entry["path"] },
      "These docs/manifest.yml entries have a missing or blank title or summary."
  end

  test "tags come from the closed lists" do
    allowed_domains = manifest.fetch("domains")
    allowed_kinds = manifest.fetch("kinds")

    bad = entries.filter_map do |entry|
      domains = entry["domains"]
      kind = entry["kind"]
      problems = []
      unless domains.is_a?(Array) && domains.any? && (domains - allowed_domains).empty?
        problems << "domains #{domains.inspect} (must be a non-empty list from #{allowed_domains.inspect})"
      end
      unless kind.is_a?(String) && allowed_kinds.include?(kind)
        problems << "kind #{kind.inspect} (must be one of #{allowed_kinds.inspect})"
      end
      "#{entry["path"]}: #{problems.join("; ")}" if problems.any?
    end

    assert_empty bad, "docs/manifest.yml has tags outside its closed lists:\n#{bullets(bad)}"
  end

  private

  def manifest
    @manifest ||= YAML.safe_load_file(MANIFEST)
  end

  def entries
    manifest.fetch("docs")
  end

  def manifest_paths
    entries.map { |entry| entry["path"] }
  end

  def docs_on_disk
    SCOPE_GLOBS.flat_map { |glob| Dir.glob(glob, base: REPO_ROOT) }.sort
  end

  def present_string?(value)
    value.is_a?(String) && !value.strip.empty?
  end

  def bullets(items)
    items.map { |item| "  #{item}" }.join("\n")
  end
end
