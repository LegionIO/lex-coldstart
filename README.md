# lex-coldstart

Imprint window and bootstrap calibration for brain-modeled agentic AI. Manages the agent's initial learning period with an accelerated consolidation multiplier and three-phase learning architecture.

## Overview

`lex-coldstart` tracks the beginning of an agent's learning period. The first 50 observations use a 3× learning multiplier. It then falls to 1× over 50 more observations. The window depends on observed interactions. Consent and action permissions remain with the host.

## Learning Phases

| Phase | Description |
|-------|-------------|
| `firmware` | Hardcoded values loaded before any observations |
| `imprint_window` | First 100 observations with a gradual return to ordinary learning |
| `continuous_learning` | Post-imprint — normal operation |

## Key Parameters

| Parameter | Value | Description |
|-----------|-------|-------------|
| Imprint duration | 100 observations | Length of the imprint window |
| Imprint multiplier | 3.0× to 1.0× | Learning boost during imprint |
| Entropy baseline | 50 observations | Minimum before entropy is meaningful |
| Self-play iterations | 100 | Bootstrap trace generation count |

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
| `:imprinting` | Fewer than 50 observations after imprint begins |
| `:consolidating` | 50 through 99 observations after imprint begins |
| `:calibrated` | 100 or more observations after imprint begins |

### Initiative for one partner

GAIA supplies the count of accepted observations for the current relationship.
The helper returns 1.0 initially, 0.5 at the baseline and 0.0 after graduation.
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

After ingestion, traces from the same markdown section are co-activated to seed Hebbian associative links. During the imprint window, ingested traces automatically receive the 3x reinforcement multiplier.

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

## License

MIT
