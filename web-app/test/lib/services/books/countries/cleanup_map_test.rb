# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Countries
      class CleanupMapTest < ActiveSupport::TestCase
        def map_from(yaml)
          file = Tempfile.new(["map", ".yml"])
          file.write(yaml)
          file.close
          CleanupMap.load(file.path)
        ensure
          file&.unlink
        end

        test "reads merges and deletions" do
          map = map_from("merge: {english: british}\ndelete: {korean-american: [korean, american], krakatoa: []}\n")

          assert_equal({"english" => "british"}, map.merges)
          assert_equal({"korean-american" => %w[korean american], "krakatoa" => []}, map.deletions)
        end

        test "retired? and survivor_slug" do
          map = map_from("merge: {english: british}\ndelete: {krakatoa: []}\n")

          assert map.retired?("english")
          assert map.retired?("krakatoa")
          assert_not map.retired?("british")
          assert_equal "british", map.survivor_slug("english")
          assert_nil map.survivor_slug("krakatoa")
          assert_nil map.survivor_slug("nowhere")
        end

        test "raises when a survivor is itself retired" do
          error = assert_raises(ArgumentError) { map_from("merge: {a: b, b: c}\n") }
          assert_match(/b/, error.message)
        end

        test "raises when a slug is both merged and deleted" do
          error = assert_raises(ArgumentError) { map_from("merge: {a: b}\ndelete: {a: []}\n") }
          assert_match(/a/, error.message)
        end

        test "raises when authors_to names a deleted slug, including itself" do
          assert_raises(ArgumentError) { map_from("delete: {a: [b], b: []}\n") }
          assert_raises(ArgumentError) { map_from("delete: {a: [a]}\n") }
        end

        test "the shipped file loads" do
          assert CleanupMap.load.retired?("english")
        end
      end
    end
  end
end
