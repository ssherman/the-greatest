# Google AdSense on the books site. Pages are edge-cached and identical for every
# visitor, so the server never decides per user: it only renders this config and
# marks eligible pages. The books--ads Stimulus controller decides client-side.
Rails.application.config.x.books_ads = ActiveSupport::OrderedOptions.new.tap do |ads|
  # Kill switch. Production serves ads only when BOOKS_ADS_ENABLED=1.
  ads.enabled = ENV["BOOKS_ADS_ENABLED"] == "1"
  ads.client = "ca-pub-2193700692946691"
  ads.script_url = "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
  ads.grid_slot = ENV["BOOKS_ADS_GRID_SLOT"].presence || (Rails.env.production? ? nil : "0000000000")
  # Seconds between "real" AdSense loads per visitor; 0 makes every non-member click real.
  # Anything that is not a whole number of seconds (a typo, a negative) falls back to the
  # default rather than raising: a boot crash would take down music and games too, and
  # .to_i would read a typo as 0, the most aggressive setting. Base 10, so "010" is 10.
  seconds = Integer(ENV.fetch("BOOKS_ADS_REAL_LOAD_AFTER_SECONDS", "180"), 10, exception: false)
  ads.real_load_after_seconds = (seconds.nil? || seconds.negative?) ? 180 : seconds
end
