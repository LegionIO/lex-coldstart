# lex-coldstart

`lex-coldstart` tracks the beginning of an agent's learning period. By default, the first 50 observations use a 3× learning multiplier. It then falls to 1× over 50 more observations. The window depends on observed interactions. Consent and action permissions remain with the host.

## Learning Phases

| Phase | Description |
|-------|-------------|
| `firmware` | Hardcoded values loaded before any observations |
| `imprint_window` | Baseline and ramp, 100 observations by default |
| `continuous_learning` | Post-imprint — normal operation |

## Imprint settings

The host and standalone helper read `extensions.coldstart`. The extension registers
its defaults when the helper loads, so overrides can specify just the keys that
change. A settings reload also restores the default for any override you remove.

| Setting | Default | Meaning |
|---------|---------|---------|
| `imprint_entropy_baseline` | 50 | Observations at the initial multiplier |
| `imprint_ramp_length` | 50 | Additional observations needed to reach 1× |
| `imprint_max_multiplier` | 3.0 | Initial learning multiplier, a finite number of at least 1 |
| `imprint_safety_bound_seconds` | 2592000 | Positive, finite elapsed time for `safety_bound_exceeded?` (30 days by default) |

Both observation counts must be positive integers. Their sum must fit the exact
integer range of a Ruby Float (up to 2⁵³). Invalid settings raise `ArgumentError`
before the helper records an observation or resets the count. A setting change
recomputes progress from the existing count. It leaves the stored history and
start time intact. Crossing the elapsed-time bound alone never adds observations
or ends imprinting.

For a 60-observation window with a 2× peak, use the following settings.

```json
{
  "extensions": {
    "coldstart": {
      "imprint_entropy_baseline": 20,
      "imprint_ramp_length": 40,
      "imprint_max_multiplier": 2.0
    }
  }
}
```

## Installation

Use Ruby 3.4 or newer and add this gem to your Gemfile.

```ruby
gem 'lex-coldstart', '>= 0.1.7'
```

## Usage

### Starting the Imprint

The startup actor and Ruby client share the same bootstrap. Calling `begin_imprint`
again preserves the count and start time. To restart the window explicitly,
use `client.begin_imprint(force: true)`.

With Legion Data 1.11.12 or newer connected to local SQLite, Coldstart stores
the bootstrap in `Legion::Data::Model::Local::Coldstart::BootstrapState`. Progress
reads leave the row unchanged. A failed write raises before the client publishes
the new count. Without a local connection the bootstrap lasts for the current
process only. The helper for one partner never reads or writes this bootstrap.

```ruby
require 'legion/extensions/coldstart/client'
client = Legion::Extensions::Coldstart::Client.new

# Load firmware and begin imprint window
result = client.begin_imprint
# => { success: true, started: true, imprint_active: true, multiplier: 3.0,
#      observation_count: 0, calibration_state: :imprinting }
```

### Recording Observations

```ruby
# Record that an observation occurred (increments counter toward entropy baseline)
client.record_observation
# => { success: true, observation_count: 1, calibration_state: :imprinting,
#      current_layer: :imprint_window, current_multiplier: 3.0 }
```

### Checking Status

```ruby
# Is the imprint window still active?
client.imprint_active?
# => { success: true, active: true }

# Get the current learning multiplier
client.current_multiplier
# => { success: true, multiplier: 3.0, imprint_active: true }

# Full progress report
client.coldstart_progress
# => { success: true, firmware_loaded: true, imprint_active: true,
#      imprint_progress: 0.01, observation_count: 1, current_multiplier: 3.0,
#      calibration_state: :imprinting, current_layer: :imprint_window }
```

## Calibration States

| State | Condition |
|-------|-----------|
| `:not_started` | Before `begin_imprint` |
| `:imprinting` | Below the configured baseline |
| `:consolidating` | At the baseline and through the ramp |
| `:calibrated` | At or beyond the sum of the baseline and ramp |

### Initiative for one partner

GAIA supplies the count of accepted observations for the current relationship.
The helper returns the fraction of the configured window remaining, from 1.0
initially to 0.0 after graduation. With the defaults, 50 observations give 0.5.
An invalid or missing count leaves uncertainty at 1.0. Repeated reads have no
effect. Self uses this signal to decide when clarification is useful.

`initiative_context` reports the same uncertainty together with the relationship
stage. Missing or zero observations give `:not_started`. The first accepted
observation starts imprinting. The configured baseline starts consolidation
and the end of the ramp marks calibration. A caller can rebuild this result
from its own saved count without accessing the installation bootstrap.

```ruby
require 'legion/extensions/coldstart/helpers/imprint'

Legion::Extensions::Coldstart::Helpers::Imprint.initiative_uncertainty(
  imprint: { observations_count: 75 }
) # => 0.25

Legion::Extensions::Coldstart::Helpers::Imprint.initiative_context(
  imprint: { observations_count: 75 }
) # => { calibration_state: :consolidating, uncertainty: 0.25 }
```

## Claude Context Ingestion

The ingest runner parses `MEMORY.md` and `CLAUDE.md` into trace candidates.
Load the optional `lex-agentic-memory` extension to store them. Without it,
`ingest_file` returns the candidates and reports zero stored traces.

```ruby
require 'legion/extensions/coldstart'

Legion::Extensions::Coldstart::Runners::Ingest.preview_ingest(
  file_path: File.expand_path('CLAUDE.md')
)

Legion::Extensions::Coldstart::Runners::Ingest.ingest_file(
  file_path: File.expand_path('MEMORY.md')
)

Legion::Extensions::Coldstart::Runners::Ingest.ingest_directory(
  dir_path: File.expand_path('project')
)
```

The parser assigns trace types from headings. Hard Rules produce firmware traces,
gotchas produce procedural traces, and architecture notes produce semantic traces.
The runner passes the shared imprint flag to Memory without recording an
observation. Memory applies its own reinforcement rules. If Memory rejects a write, the result
reports `success: false` and counts only the traces Memory accepted.

### Ingestion settings

Use `extensions.coldstart.ingest` to adjust future imports and previews.
Unrecognized headings use `default_trace_type`, which defaults to `semantic`
and also accepts `procedural` or `identity`. Only Hard Rules can create firmware
traces. Their confidence stays at 1.0 and their valence stays neutral.

`confidence` defaults to 0.7 for other traces. Confidence and intensity range
from 0 to 1. Valence ranges from −1 to 1. Each field can be set independently.

| Key under `ingest.sections` | Valence | Intensity |
|---|---:|---:|
| `default` | 0.1 | 0.3 |
| `gotchas` | −0.4 | 0.5 |
| `architecture` | 0.3 | 0.4 |
| `dependencies` | 0.1 | 0.3 |
| `hard_rules` | 0.0 (fixed) | 0.8 |

`coactivation_limit` selects how many accepted traces to link within each file
and section. The default and maximum are 10, bounding the work to 45 pairs.
Set it to 0 to store traces without linking them. Use `store_traces: false`
on the runner to skip storage for a single call.

This example sets general confidence to 0.6, disables linking and changes only
the intensity of architecture notes.

```json
{
  "extensions": {
    "coldstart": {
      "ingest": {
        "confidence": 0.6,
        "coactivation_limit": 0,
        "sections": { "architecture": { "intensity": 0.9 } }
      }
    }
  }
}
```

## Development

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop
```

## License

MIT
