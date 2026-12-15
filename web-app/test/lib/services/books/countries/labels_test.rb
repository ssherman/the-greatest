require "test_helper"

module Services
  module Books
    module Countries
      class LabelsTest < ActiveSupport::TestCase
        setup do
          @list = ::Books::List.create!(name: "Labels Crossing List", status: :approved)
          ListItem.create!(list: @list, listable: books_books(:of_mice_and_men), position: 1)
          ::RankedList.create!(list: @list, ranking_configuration: ranking_configurations(:books_global))
          @dir = Dir.mktmpdir
        end

        teardown { FileUtils.remove_entry(@dir) }

        def write_file(hash)
          path = File.join(@dir, "labels.yml")
          File.write(path, hash.to_yaml)
          path
        end

        def crossing_for(result)
          result.data[:crossings].find { it[:list_id] == @list.id }
        end

        test "dry run reports changes, missing and unknown slugs, and writes nothing" do
          path = write_file("japanese" => "western", "french" => "western", "nowhere" => "asian")

          result = Labels.call(path: path)

          assert result.success?
          assert_equal [{slug: "japanese", from: ["asian"], to: ["western"]}], result.data[:changes]
          assert_equal ["nowhere"], result.data[:unknown_in_file]
          assert_includes result.data[:missing_from_file], "algerian"
          assert_not_includes result.data[:missing_from_file], "french"
          assert_equal ["asian"], books_countries(:japanese).reload.labels
        end

        test "a null entry clears the label" do
          result = Labels.call(path: write_file("french" => nil))

          assert_equal [{slug: "french", from: ["western"], to: []}], result.data[:changes]
        end

        test "reports a list that crosses the western threshold" do
          result = Labels.call(path: write_file("japanese" => "western"))

          crossing = crossing_for(result)
          assert_equal [0.0, 100.0], [crossing[:before], crossing[:after]]
          assert_equal "Labels Crossing List", crossing[:name]
        end

        test "reports a crossing back below the threshold and ignores location specific lists" do
          books_countries(:japanese).update!(labels: ["western"])
          @list.update!(location_specific: true)
          assert_nil crossing_for(Labels.call(path: write_file("japanese" => "asian")))

          @list.update!(location_specific: false)
          crossing = crossing_for(Labels.call(path: write_file("japanese" => "asian")))
          assert_equal [100.0, 0.0], [crossing[:before], crossing[:after]]
        end

        test "no crossing when the percentage stays on one side" do
          assert_nil crossing_for(Labels.call(path: write_file("japanese" => "african")))
        end

        test "apply writes the labels and a second run reports no changes" do
          path = write_file("japanese" => "western", "french" => nil, "algerian" => "african")

          result = Labels.call(path: path, apply: true)

          assert_equal 3, result.data[:changes].size
          assert_equal [["western"], [], ["african"]], [books_countries(:japanese), books_countries(:french), books_countries(:algerian)].map { it.reload.labels }
          assert_empty Labels.call(path: path, apply: true).data[:changes]
        end

        test "fails on a label that is not a region tag" do
          result = Labels.call(path: write_file("japanese" => "martian"))

          assert_not result.success?
        end
      end
    end
  end
end
