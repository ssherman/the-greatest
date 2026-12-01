require "test_helper"

module Services
  module Books
    module Titles
      class CompareTest < ActiveSupport::TestCase
        test "case, punctuation and spacing do not make a different title" do
          assert Compare.same?("Confucian china and its modern fate, vol. 1", "Confucian China and Its Modern Fate, Vol. 1")
          assert Compare.same?("Whatever it takes", "Whatever  It Takes!")
        end

        test "different words or accents make a different title" do
          refute Compare.same?("Transit Maps of the World", "Metro Maps of the World")
          refute Compare.same?("Na vlnach TSF", "Na vlnách TSF")
        end

        test "non-Latin titles keep their letters" do
          assert_equal "曙光の章", Compare.normalize("曙光の章 ")
          refute Compare.same?("曙光の章", "昭和史")
          assert_equal "smrt krásných srnců", Compare.normalize("Smrt krásných srnců.")
        end

        test "subtitle_in_title? is true only when the title ends with the subtitle as whole words" do
          assert Compare.subtitle_in_title?("Whatever It Takes: Geoffrey Canada's Quest to Change Harlem and America",
            "Geoffrey Canada's Quest to Change Harlem and America")
          refute Compare.subtitle_in_title?("Surprised by Sin", "The Reader in Paradise Lost")
          refute Compare.subtitle_in_title?("Krakatit", "Krakatit")
          refute Compare.subtitle_in_title?("Underworld", "World")
          refute Compare.subtitle_in_title?("Dune", nil)
        end
      end
    end
  end
end
