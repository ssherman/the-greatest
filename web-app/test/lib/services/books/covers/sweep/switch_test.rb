# frozen_string_literal: true

require "test_helper"

module Services
  module Books
    module Covers
      module Sweep
        class SwitchTest < ActiveSupport::TestCase
          setup do
            @settings = Rails.application.config.x.book_covers
            @original = @settings.sweep_enabled
            @redis = ::Books::OpenLibrary::FakeRedis.new
            @switch = Switch.new(redis: @redis)
          end

          teardown { @settings.sweep_enabled = @original }

          test "pause and resume flip the flag" do
            assert_not @switch.paused?
            @switch.pause!
            assert @switch.paused?
            @switch.resume!
            assert_not @switch.paused?
          end

          test "running? needs the setting on and no pause" do
            @settings.sweep_enabled = true
            assert Switch.running?(redis: @redis)
            @switch.pause!
            assert_not Switch.running?(redis: @redis)
            @switch.resume!
            @settings.sweep_enabled = false
            assert_not Switch.running?(redis: @redis)
          end
        end
      end
    end
  end
end
