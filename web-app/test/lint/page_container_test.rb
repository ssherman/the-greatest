# frozen_string_literal: true

require "test_helper"

# Guardrail: a page must not add its own Tailwind `container`.
#
# Every layout already wraps the page in <main class="container mx-auto px-4
# py-8">. A view that adds a second container doubles the side padding, picks
# its own width, and drifts from its neighbours: that drift is how the account
# pages ended up looking like they came from different sites. Pages use
# PageComponent (shape: :wide or :narrow) instead; see docs/guides/style-guide.md.
#
# EXEMPT: files that legitimately need a container because they render outside
# <main>. Permanent, each with its reason.
#
# ALLOWLIST: pages that still nest a container and have not been moved onto
# PageComponent yet (music, games, movies, membership, list submissions). It
# exists to shrink. If you trip this guard, use PageComponent in the file you
# touched -- do not add it here. When you fix a file on the list, delete its
# entry; "allowlist has no stale entries" fails until you do.
#
# Matching is by whole class token, so `autocomplete-container` and
# `@container` are not offences. Same scanning approach, and the same known
# blind spots (classes built in Ruby interpolation or arrays), as
# test/lint/daisyui_v4_classes_test.rb.
class PageContainerTest < ActiveSupport::TestCase
  EXEMPT = {
    "app/components/footer_component.html.erb" => "renders outside <main>, so it needs its own container"
  }.freeze

  ALLOWLIST = %w[
    app/views/games/categories/show.html.erb
    app/views/games/default/index.html.erb
    app/views/games/games/show.html.erb
    app/views/games/ranked_items/index.html.erb
    app/views/games/searches/index.html.erb
    app/views/list_submissions/new.html.erb
    app/views/list_submissions/thanks.html.erb
    app/views/membership/show.html.erb
    app/views/membership/thanks.html.erb
    app/views/movies/default/index.html.erb
    app/views/music/albums/categories/show.html.erb
    app/views/music/albums/lists/index.html.erb
    app/views/music/albums/lists/show.html.erb
    app/views/music/albums/ranked_items/index.html.erb
    app/views/music/albums/show.html.erb
    app/views/music/artists/categories/show.html.erb
    app/views/music/artists/ranked_items/index.html.erb
    app/views/music/artists/show.html.erb
    app/views/music/categories/show.html.erb
    app/views/music/default/index.html.erb
    app/views/music/lists/index.html.erb
    app/views/music/searches/index.html.erb
    app/views/music/songs/lists/index.html.erb
    app/views/music/songs/lists/show.html.erb
    app/views/music/songs/ranked_items/index.html.erb
    app/views/music/songs/show.html.erb
  ].freeze

  test "no page adds its own container outside the allowlist" do
    unexpected = offenders - ALLOWLIST - EXEMPT.keys

    assert_empty unexpected,
      "These file(s) add their own `container`, but the layout's <main> already provides one:\n" \
      "#{unexpected.map { |f| "  #{f}" }.join("\n")}\n" \
      "Wrap the page in PageComponent (shape: :wide or :narrow) instead -- see docs/guides/style-guide.md. " \
      "Do not add the file to ALLOWLIST in #{__FILE__}."
  end

  test "allowlist has no stale entries" do
    stale = ALLOWLIST - offenders

    assert_empty stale,
      "These ALLOWLIST entries in #{__FILE__} no longer add a container -- the file(s) were " \
      "moved onto PageComponent. Delete the entries so the allowlist keeps shrinking:\n" \
      "#{stale.map { |f| "  #{f}" }.join("\n")}"
  end

  private

  def offenders
    @offenders ||= target_files.select { |path| container_class?(strip_comments(File.read(Rails.root.join(path)))) }
  end

  def target_files
    Dir.glob(Rails.root.join("{app/views,app/components}/**/*"))
      .select { |path| File.file?(path) }
      .map { |path| Pathname.new(path).relative_path_from(Rails.root).to_s }
      .reject { |path| path.start_with?("app/views/layouts/", "app/views/admin/", "app/components/admin/") }
      .sort
  end

  def strip_comments(content)
    content
      .gsub(/<%#.*?%>/m, "")
      .gsub(/^\s*#.*$/, "")
  end

  def container_class?(content)
    content.scan(/\bclass(?:Name)?\s*[:=]\s*(["'`])(.*?)\1/m).any? do |_quote, value|
      value.split(/\s+/).include?("container")
    end
  end
end
