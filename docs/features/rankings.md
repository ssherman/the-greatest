# Item Rankings Feature

## Overview

The Item Rankings feature calculates aggregate rankings across all media types (albums, books, movies, games, songs) using the `weighted_list_rank` gem. This feature allows users to see master rankings that combine multiple curated lists with weighted scoring.

Frozen monthly copies of the books ranking are described in `docs/features/ranking-archives.md`.

## Architecture

The system uses a service object pattern with type-specific calculators:

```
ItemRankings::Calculator (base class)
├── ItemRankings::Music::Albums::Calculator
├── ItemRankings::Music::Songs::Calculator
├── ItemRankings::Books::Calculator
├── ItemRankings::Movies::Calculator
└── ItemRankings::Games::Calculator
```

## Core Classes

### ItemRankings::Calculator

Base calculator class that implements the core ranking algorithm using the `weighted_list_rank` gem.

#### Key Methods

- `call()` - Main entry point that performs ranking calculation
- `item_type()` - Abstract method for subclasses to define item type

#### Return Value

Returns an `ItemRankings::Calculator::Result` struct with:
- `success?` - Boolean indicating if calculation succeeded
- `data` - Array of ranking data from weighted_list_rank gem
- `errors` - Array of error messages if calculation failed

#### Algorithm Parameters

Uses configurable parameters from `RankingConfiguration`:
- `exponent` - Controls score distribution curve (default: 3.0)
- `bonus_pool_percentage` - Percentage of total score pool for bonuses (default: 3.0)
- `apply_list_dates_penalty` - Whether to apply date-based penalties (default: true)
- `max_list_dates_penalty_age` - Maximum age for penalties (default: 50 years)
- `max_list_dates_penalty_percentage` - Maximum penalty percentage (default: 80%)
- `voter_count_full_credit` - Voter count at which the voter-count penalty reaches zero (default: blank, meaning the median of the ranking's lists)
- `voter_count_curve_exponent` - How quickly that penalty fades as panels grow (default: 1.5)
- `typical_list_length` - The list length the position bonus is scaled by (default: blank, meaning the median length of all lists of that type). See "Typical list length" below

### ItemRankings::List

Wrapper class for weighted_list_rank gem representing a ranked list.

#### Constructor
```ruby
ItemRankings::List.new(list_id, weight, items)
```

- `list_id` - Database ID of the list
- `weight` - Numerical weight of the list in rankings
- `items` - Array of ItemRankings::Item objects

### ItemRankings::Item

Wrapper class for weighted_list_rank gem representing an item in a list.

#### Constructor
```ruby
ItemRankings::Item.new(item_id, position, score_penalty = nil)
```

- `item_id` - Database ID of the item being ranked
- `position` - Position of item in the list (1-based)
- `score_penalty` - Optional penalty multiplier (0.0-1.0)

## Database Integration

### Database Updates

The calculator uses `upsert_all` for performance when updating ranked items:

```ruby
RankedItem.upsert_all(
  ranked_items_data,
  unique_by: [:item_id, :item_type, :ranking_configuration_id],
  update_only: [:rank, :score]
)
```

This ensures:
- No duplicate ranked items
- Preserves `created_at` timestamps
- Updates `rank` and `score` on subsequent calculations
- Atomic transaction for data consistency

### Cleanup

After each calculation, removes ranked items that are no longer in the ranking:

```ruby
ranking_configuration.ranked_items
  .where(item_type: item_type)
  .where.not(item_id: current_item_ids)
  .delete_all
```

## Typical list length

A book near the top of a list earns a position bonus on top of the list's weight. The size of that
bonus is divided by one number, the typical list length. A higher number makes position matter less.

`RankingConfiguration#list_length_rule` returns it, and both the calculator and the public `/rankings`
page read it from there:

- **`typical_list_length` set** (integer 2..10,000): that number. The median is never queried.
- **Blank (the default)**: `List.median_list_count`, the median item count of every list of that type
  that has items. It includes lists that are on no ranking, or only on a year ranking.

The length of an individual list almost cancels out of the formula, so this number works as one
dial for the whole ranking. With an exponent of 3 and a bonus pool of 3, first place on a list is
worth about `12 / typical length` extra, as a share of the list's weight: 55% at 22, 34% at 35, 24% at 50.

A blank ranking is therefore rescored whenever lists are added, old lists included. On 2026-12-27
about 100 mostly short books lists took the median from 25 to 22. That made *In Search of Lost Time*
the #1 book, although the new lists that name it gave it 2 points. The fixed number exists to stop that.
Changing it moves every score on the ranking, so compare before and after.

Design, simulation and the choice of 35 for books:
`docs/superpowers/specs/2026-12-27-fixed-typical-list-length-design.md`.

## Type-Specific Calculators

Each media type has its own calculator that inherits from the base class:

### ItemRankings::Music::Albums::Calculator
- `item_type`: "Music::Album"

### ItemRankings::Music::Songs::Calculator
- `item_type`: "Music::Song"

### ItemRankings::Books::Calculator
- `item_type`: "Book"

### ItemRankings::Movies::Calculator
- `item_type`: "Movie"

### ItemRankings::Games::Calculator
- `item_type`: "Game"

## Penalty System

The system supports optional date-based penalties for items that were new when the list naming them came out. The closer the item's release year is to the list's year, the larger the penalty; an item older than `max_age` at that point has none. A list with no year counts as published this year, and a yearly award or an item with no year always takes the full penalty (`ItemRankings::DatePenalty`).

Every active list has a `year_published`: `List` fills a blank one with its `covered_year`, else the current year, when it is saved. A list still waiting for review keeps the blank. The users' favorites list is dated to the current year on every run. `bin/rails lists:missing_years` prints lists with no year, in every domain, and `bin/rails lists:default_missing_years` dates the active ones.

### Penalty Calculation

```ruby
def calculate_score_penalty(list, list_item)
  # Full penalty for a yearly award, or an item with no year
  return max_penalty_percentage / 100.0 if list.yearly_award? || item.release_year.nil?

  # A list with no year counts as published this year
  year_difference = (list.year_published || Date.current.year) - item.release_year
  
  # Full penalty for items published after list creation
  return max_penalty_percentage / 100.0 if year_difference <= 0
  
  # No penalty for very old items
  return nil if year_difference > max_age
  
  # Graduated penalty based on age
  penalty_factor = (max_age - year_difference).to_f / max_age
  (penalty_factor * max_penalty_percentage) / 100.0
end
```

### Penalty Examples

With `max_age: 50` and `max_penalty_percentage: 80`:

- Album from 2020 on list from 2010: 80% penalty (anachronistic)
- Album from 1970 on list from 2000: ~40% penalty (30 years old)
- Album from 1950 on list from 2000: No penalty (too old to penalize)

### Penalty guidance and null curves (books)

- `penalties.guidance` is the agent-facing rule for applying a penalty; `description` is the reader blurb. See `docs/features/list-audits.md`.
- A null `number_of_voters` or `num_years_covered` means **no** penalty from that curve. Null is right for an all-time list's years; an unknown voter count should instead carry `voter_count_unknown`.
- The voter-count penalty has two modes, on every domain's rankings (not only books), chosen per ranking configuration by `voter_count_full_credit` (integer 2..1,000,000, nullable). **Blank (the default): the median rule**, unchanged: the penalty fades out at the median `number_of_voters` of the ranking's lists (50 when there are none) with `max * (1 - voters/median)^2`. **Set to N: a fixed log curve**, `max * (1 - ln(voters) / ln(N))^k`, clamped to `0..max`, where `k` is `voter_count_curve_exponent` (decimal, default 1.5, > 0 and <= 10; ignored while the number is blank). A list with N or more voters pays 0; one voter or fewer pays the maximum in both modes; a null count pays nothing in both. The fixed mode never queries the median. `RankingConfiguration#voter_count_rule` hands the calculator the mode; `WeightCalculatorV1#voter_count_penalty` applies it and records `full_credit_voter_count`, `exponent` and `log_ratio` in the stored details (median mode keeps `median_voter_count` and `ratio`). Design: `docs/superpowers/specs/2026-12-05-voter-count-full-credit-setting-design.md`.
- `high_quality_source` multiplies the list's total penalty by 2/3.
- A books list with more than 1,000 voters (`WeightCalculatorV1::BOOKS_CROWD_VOTER_THRESHOLD`) pays neither `voter_names_unknown` (12) nor `voter_count_estimated` (18), even when the flag is true. The calculator records each skipped one under `calculated_weight_details["waived_penalties"]` (with `would_have_cost` and the reason), never under `"penalties"`, so the "N things lower it" line and the public API's `penalties` count only what lowered the weight. The list page's weight card shows them under "Not charged". Music and games keep charging both.
- A books list with one voter (`number_of_voters` 1 or less) pays nothing for penalty 8, "Voters: are mostly from a single country/location" (`WeightCalculatorV1::BOOKS_SINGLE_VOTER_LOCATION_PENALTY_ID`), even when it is attached. One person always comes from one country, and the voter-count curve already charges its maximum at one voter. That is why a configuration that does not charge the voter-count penalty (a member can switch it off) keeps charging 8. It is recorded under `"waived_penalties"` with reason `single_voter` and shown under "Not charged" on the list page. Music and games keep charging it. Design: `docs/superpowers/specs/2026-12-03-single-voter-location-penalty-waiver-design.md`.
- Some penalties have no application on the books primary configuration and cost nothing there. A null `value_on_primary` in `get_admin_list` or `list_admin_penalties` shows which.
- `creator_specific` has no books penalty row.
- Geography on books is the `location_specific` flag (penalty 15, 20 on the books configurations) plus penalty 46 (15) when the place is smaller than a country. The per-place penalties no longer exist; see `docs/features/list-audits.md`.
- Editing a list's fields or penalties never changes its weight; refresh the ranking configuration.

## Background Processing

### Recalculation is coalesced

Every ranking recalculation, for every domain, global or member-owned, is requested through
`Services::RankingConfigurations::RequestRefresh` and run by `RankingConfigurations::RefreshJob`:

```ruby
Services::RankingConfigurations::RequestRefresh.call(config: config)                       # now
Services::RankingConfigurations::RequestRefresh.call_for_ids(ids, delay: 5.minutes)        # after a burst
```

- **The claim is the coalescing.** One conditional UPDATE moves the row from `idle`/`failed` to
  `queued`. While it is `queued` or `running`, every further request is refused, so 500 merges
  touching the primary queue one run. A row stuck in progress for longer than
  `RankingConfiguration::REFRESH_STALE_AFTER` (1 hour) can be claimed again.
- **Delays:** automatic triggers (record merges, Goodreads verdicts, the provisional revert) wait
  5 minutes so a burst collects. Buttons, dynamic lists and the 04:00 author cron run at once.
- **Queues:** global configurations go on `default`, members' on `low`.
- **One job, in order:** `RefreshJob` starts only from `queued`, reweighs, ranks, and then, for
  the books default primary only, requests the authors primary refresh and enqueues
  `Books::ReindexRankedFieldsJob`. Every run also requests a CSV regenerate.
- **Graceful restart:** on `Sidekiq::Shutdown` mid-run the job hands the row back to `queued` and
  re-raises, so the job Sidekiq pushed back reruns instead of finding a `running` row and skipping.
- **Accepted trade-off:** a change that lands while a run is `running` is not guaranteed its own
  run; it waits for the next trigger. Triggers are frequent and public pages are served from the
  Cloudflare cache.
- The 04:00 author cron no longer raises when its request is refused or fails to enqueue, so a
  failed enqueue waits for the next nightly run or the next trigger.

## Usage Examples

### Manual Calculation

```ruby
# Get a ranking configuration
config = RankingConfiguration.find(1)

# Calculate rankings synchronously
result = config.calculate_rankings

if result.success?
  puts "Calculated rankings for #{config.ranked_items.count} items"
  puts "Top item: #{config.ranked_items.order(:rank).first.item.title}"
else
  puts "Calculation failed: #{result.errors}"
end
```

### Background Calculation

```ruby
# Queue a ranking refresh (refused if one is already queued or running)
config = RankingConfiguration.find(1)
Services::RankingConfigurations::RequestRefresh.call(config: config)
```

### Accessing Results

```ruby
config = RankingConfiguration.find(1)

# Get top 10 ranked items
top_items = config.ranked_items
  .includes(:item)
  .order(:rank)
  .limit(10)

top_items.each do |ranked_item|
  puts "#{ranked_item.rank}. #{ranked_item.item.title} (#{ranked_item.score.round(2)})"
end
```

## Performance Considerations

### Database Optimization

- Uses `includes` for eager loading to prevent N+1 queries
- `upsert_all` for efficient batch updates
- Database indexes on `item_id`, `item_type`, `ranking_configuration_id`
- Atomic transactions for data consistency

### Calculation Efficiency

- Filters out unverified list items (`listable_id.nil?`)
- Only processes active lists (`status: :active`)
- Caches calculator instances per ranking configuration

### Memory Management

- Processes items in batches during database updates
- Cleans up stale ranked items after each calculation
- Minimal object creation in hot paths

## Testing

Comprehensive test suite covers:

- Algorithm correctness with different parameters
- Database integration and upsert behavior
- Error handling and edge cases
- Performance with large datasets
- Penalty calculation logic
- Background job processing

### Test Categories

1. **Unit Tests**: Individual calculator methods
2. **Integration Tests**: Full ranking calculations
3. **Performance Tests**: Large dataset handling
4. **Edge Case Tests**: Empty lists, invalid data
5. **Configuration Tests**: Different parameter effects

## Configuration

### Ranking Configuration Model

Key configuration parameters:

```ruby
class RankingConfiguration < ApplicationRecord
  validates :exponent, presence: true, numericality: { greater_than: 0, less_than_or_equal_to: 10 }
  validates :bonus_pool_percentage, presence: true, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  validates :min_list_weight, presence: true, numericality: { only_integer: true }
end
```

### Default Values

- `exponent`: 3.0 (exponential scoring curve)
- `bonus_pool_percentage`: 3.0% (bonus distribution)
- `apply_list_dates_penalty`: true (enable date penalties)
- `max_list_dates_penalty_age`: 50 years
- `max_list_dates_penalty_percentage`: 80%
- `voter_count_full_credit`: blank (median of the ranking's lists)
- `voter_count_curve_exponent`: 1.5
- `typical_list_length`: blank (median length of all lists of that type)

## Admin Interface

### Avo Resources

Enhanced Avo admin interface for managing rankings:

#### RankedItem Resource
- Default sort by rank (1 first, 2 second, etc.)
- Formatted item display showing title/name and type
- Rounded score display (3 decimal places)
- Readonly polymorphic association handling

#### Refresh Rankings Action
- Manual trigger for ranking recalculation
- Available on RankingConfiguration resources
- Queues background job for processing

## Error Handling

### Common Errors

1. **Missing Configuration**: `ActiveRecord::RecordNotFound`
2. **Algorithm Errors**: Captured in `Result.errors`
3. **Database Errors**: Wrapped in transaction rollback
4. **Invalid Parameters**: Validation errors on configuration

### Error Recovery

- Failed calculations don't affect existing ranked items
- Detailed error logging for debugging
- Graceful handling of missing or invalid data
- Retry mechanisms for transient failures

## Future Enhancements

### Planned Features

1. **Caching Layer**: Redis caching for frequently accessed rankings
2. **Incremental Updates**: Only recalculate changed items
3. **Real-time Updates**: WebSocket notifications for ranking changes
4. **Advanced Penalties**: Custom penalty functions per configuration
5. **Ranking History**: Track ranking changes over time
6. **API Endpoints**: REST API for external access to rankings

### Performance Optimizations

1. **Parallel Processing**: Multi-threaded calculations for large datasets
2. **Materialized Views**: Database views for common ranking queries
3. **Batch Processing**: Chunked processing for memory efficiency
4. **Smart Invalidation**: Only recalculate when relevant data changes