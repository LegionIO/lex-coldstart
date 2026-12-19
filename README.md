# lex-coldstart

Imprint window and bootstrap calibration for brain-modeled agentic AI. Manages the agent's initial learning period with an accelerated consolidation multiplier and three-phase learning architecture.

## Overview

`lex-coldstart` tracks the beginning of an agent's learning period. By default, the first 50 observations use a 3× learning multiplier. It then falls to 1× over 50 more observations. The window depends on observed interactions. Consent and action permissions remain with the host.

## Learning Phases

| Phase | Description |
|-------|-------------|
| `firmware` | Hardcoded values loaded before any observations |
| `imprint_window` | Baseline and ramp, 100 observations by default |
| `continuous_learning` | Post-imprint — normal operation |

## Imprint settings

The host and standalone helper read `extensions.coldstart`. Omitted keys keep their defaults.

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

Add to your Gemfile:

```ruby
gem 'lex-coldstart'
```

## Usage

### Starting the Imprint

Inside a running LegionIO host, the client uses the shared bootstrap.

```ruby
require 'legion/extensions/coldstart/client'
client = Legion::Extensions::Coldstart::Client.new

# Load firmware and begin imprint window
result = client.begin_imprint
# => { started: true, imprint_active: true, multiplier: 3.0,
#      observation_count: 0, calibration_state: :imprinting }
```

### Recording Observations

```ruby
# Record that an observation occurred (increments counter toward entropy baseline)
client.record_observation
# => { observation_count: 1, calibration_state: :imprinting, current_layer: :imprint_window, current_multiplier: 3.0 }
```

### Checking Status

```ruby
# Is the imprint window still active?
client.imprint_active?
# => { active: true }

# Get the current learning multiplier
client.current_multiplier
# => { multiplier: 3.0, imprint_active: true }

# Full progress report
client.coldstart_progress
# => { firmware_loaded: true, imprint_active: true,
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

```ruby
require 'legion/extensions/coldstart/helpers/imprint'

Legion::Extensions::Coldstart::Helpers::Imprint.initiative_uncertainty(
  imprint: { observations_count: 75 }
) # => 0.25
```

## Claude Context Ingestion

`lex-coldstart` includes a parser and ingest runner for bridging Claude Code's auto-memory (MEMORY.md) and project CLAUDE.md files into the agent's lex-memory trace store. This is the primary bootstrap mechanism for seeding an agent's long-term memory from existing documentation.

```ruby
# Ingest a single file
Legion::Extensions::Coldstart::Runners::Ingest.ingest_file(
  file_path: '/Users/me/.claude/projects/myproject/MEMORY.md'
)
# => { file: '...', file_type: :memory, traces_parsed: 133, traces_stored: 133, traces: [...] }

# Ingest a full CLAUDE.md directory tree (recursive)
Legion::Extensions::Coldstart::Runners::Ingest.ingest_directory(
  dir_path: '/Users/me/rubymine/legion'
)
# => { directory: '...', files_found: 66, total_parsed: 1546, total_stored: 1546, files: [...] }

# Preview without storing
Legion::Extensions::Coldstart::Runners::Ingest.preview_ingest(
  file_path: '/Users/me/rubymine/legion/CLAUDE.md'
)
# => { file: '...', file_type: :claude_md, traces: [...] }
```

Trace types are assigned from section headings: "Hard Rules"/"firmware" sections become `:firmware` traces (never decay), gotcha sections become `:procedural`, architecture sections become `:semantic`.

After ingestion, traces from the same markdown section are co-activated to seed Hebbian associative links. The ingest runner passes the active imprint flag to the memory extension, which applies its own reinforcement rules.

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

## License

MIT
