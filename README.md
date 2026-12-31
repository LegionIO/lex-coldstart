# lex-coldstart

Coldstart starts or resumes an installation’s learning window after the host
checks its controls. It also calculates a separate window for each
relationship and ranks evidence from approved local documents. Reading a file,
starting the process and running a tick add zero observations.

Use Ruby 3.4 or newer.

```ruby
gem 'lex-coldstart', '>= 0.1.9'
```

## Operation logs

The Once actor and direct GAIA calls use Legion's native logger. At debug level,
follow the live controls and the relationship's calibration stage. At info
level, `action=begin_imprint` reports readiness and elapsed milliseconds,
`action=accept_observation` distinguishes new receipts from replays, and
`action=reference_candidates` reports the matched and selected counts.
Warnings identify failed controls, unavailable storage, incomplete writes and
rejected file previews. No document content or observation text is logged.

## Installation readiness

The host installs a local verifier with
`Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with`. Its block must
run the host’s live containment, human authorization and privacy checks and
return the results under `:containment`, `:authority` and `:privacy`. Install
the verifier during agent startup, refresh it after extension discovery and
detach it with `verify_with { nil }` at shutdown. Reinstall it after each
local database reconnect, including when reopening the same file. Each
registration belongs to that owner lifecycle. After draining active work, call
`Bootstrap.reset!` before replacing or clearing the local owner; it clears the
instance and verifier registration. Coldstart retains no connection identity and
does not detect an uncoordinated local-to-local reconnect. Only three explicit `true`
results establish readiness. A previous success in SQLite cannot replace them.

The host’s `Once` actor runs `Legion::Extensions::Coldstart::Runners::Coldstart.begin_imprint` through the
normal job engine without creating a task row, starting a relationship or
subscribing to a queue. A host can also start the installation before the
actor fires. Repeated starts preserve the original time and count.

```ruby
require 'legion/extensions/coldstart/client'

client = Legion::Extensions::Coldstart::Client.new
client.begin_imprint
client.coldstart_progress.slice(:scope, :firmware_loaded, :firmware_checks,
                                :observation_count, :current_layer)
```

Without a verifier, startup reports `success: false` and
`reason: :firmware_unavailable`. Status rechecks live controls and returns
`scope: :installation`. An unavailable control leaves the installation in
`:firmware` with a 1× multiplier. Neither a task payload nor a document can
enable a missing control.

### Observation accounting

The owner of an accepted human action calls
`Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.accept_observation(event_id: digest)`.
Supply a stable, opaque, lowercase SHA-256
digest for the unique occurrence. The receipt stores only that digest.
The receipt is inserted once, followed by a separate arithmetic count and
calibration update. Confirmed writes return `recorded: true`, `duplicate: false`
and the actual returned count. A duplicate returns `success: true`,
`recorded: false`, `duplicate: true` without further work or new count evidence.
It does not establish whether an earlier count update completed. An actual failed
or uncertain write returns `success: false`, `complete: false`, the original
`event_id`, `failed_operation` and an unknown count. A count failure retains the
receipt; a later duplicate never credits it again. No automatic retry,
compensation or cross-row atomicity is provided. A confirmed action arriving
before the startup actor is retained.

Legion Data 1.11.24 or newer manages the local `bootstrap_state` and
`coldstart_receipts` tables. Upgrade the local migrations before accepting
events. Without a local connection the manual client can use process-local
state, but the owner cannot receive a durable acknowledgement.

The explicit local client retains `record_observation` and
`begin_imprint(force: true)` for manual administration of a verified
installation. A forced restart clears the installation count and starts a
fresh window. It preserves replay protection and all relationship history.
Neither manual operation is available as a task.

## One relationship

Use only the accepted observation count and creation time for the selected
person on this agent. With the default settings, the multiplier is 3× at 50
observations, 2× at 75 and 1× at 100.

```ruby
require 'legion/extensions/coldstart/helpers/imprint'

Legion::Extensions::Coldstart::Helpers::Imprint.relationship(
  observations_count: 75, started_at: Time.utc(2026, 1, 1)
)
# => { observations_count: 75, active: true, multiplier: 2.0,
#      calibration_state: :consolidating, uncertainty: 0.25 }
```

`initiative_context(imprint:)` returns the stage and uncertainty alone.
Missing or zero observations give `:not_started`. An accepted observation
begins `:imprinting`. The baseline starts `:consolidating`, and the end of the
ramp gives `:calibrated`. Elapsed time supplies no evidence.

## Approved project references

At verified owner selection and when making a decision, the host obtains the
current approved references for the exact agent, person and project. It passes
those grants and the local Knowledge matcher to
`Legion::Extensions::Coldstart::Helpers::Reference.candidates(scope:, references:, cues:, matcher:)`. Each
match must pass the owner’s scope check. Repeat the lookup after a revocation,
scope change or revision change. Do not reuse references from an earlier
decision.

The result contains only `document_id`, passage `id` and `matched_count` for
each selected document. The host may use that evidence to choose a relevant
clarification. A file cannot grant permissions, establish a preference, answer a
question or advance the relationship counter.

## Upgrading local previews from 0.1.7

**Upgrade the host CLI and API alongside Coldstart.** With the current CLI,
run `legionio coldstart preview PATH` for a local preview. To approve one
specific file revision for the current person, use
`legionio coldstart ingest FILE --approve`. Only the local command reads
the file. Applications can preview documents using this instance-only API.

```ruby
require 'legion/extensions/coldstart/ingest'

reader = Legion::Extensions::Coldstart::Ingest.new
reader.preview_ingest(file_path: File.expand_path('CLAUDE.md'))
reader.ingest_directory(dir_path: File.expand_path('project'), store_traces: false)
```

The reader accepts an explicit Markdown file or an explicit directory.
The directory pattern defaults to `**/{CLAUDE,MEMORY}.md`. Directory
traversal skips hidden entries and symbolic links. A preview returns attributed
`:imprint` candidates to the local caller and stores zero traces.
Default calls and `store_traces: false` remain previews. Explicit `.` directory
previews are supported by the instance API. Keep preview content local.

### Explicit local Memory imports

With optional `lex-agentic-memory` 0.2.27 or newer available in the application's
bundle, an instance can commit the parsed candidates to native local SQLite:

```ruby
reader.ingest_file(file_path: File.expand_path('CLAUDE.md'), store_traces: true)
reader.ingest_directory(dir_path: File.expand_path('project'), store_traces: true)
```

Configure a real non-default `extensions.agentic.memory.agent_id`, or supply an
explicit `agent_id:` on the instance call. The same agent ID selects these rows
for Memory reads and associations. No human identity or owner tag is inferred
from the document. Missing Memory, invalid scope or unavailable local storage
returns `success: false` with `error:`; there is no shared cache, remote SQL or
memory-only fallback.

Applications initialize their Legion settings before importing. The paired CLI
uses its existing settings loader without resolving secrets before local ingest;
the importer preserves the caller's loaded configuration and overlays.

The reader validates the whole bounded batch before loading optional Memory or
opening storage. It opens only `Legion::Data::Local`, using its existing settings
and migrations, and closes only a connection it opened. A caller-owned connection
stays open and must already have the native Memory and Coldstart migrations
registered. Invoke the importer outside a caller-owned database transaction so
its individual acknowledgements describe completed writes.

Traces and bounded same-section coactivations are individually flushed through
Memory's existing native store. Coldstart adds no transaction. File imports report
`traces_stored`; directory imports report `total_stored`. `committed: true` and
`complete: true` mean all operations returned confirmed success, without a batch
atomicity claim. Failure preserves confirmed rows and returns `complete: false`,
the confirmed trace/link counts, original `prepared_trace_ids` and any pending
trace or link. An uncertain operation reports `committed: nil` and unknown total
counts. There is no automatic retry or compensation. Published Memory 0.2.27
retains its own existing per-flush persistence internals. Keep the local store
stable through the host's normal setup, drain and close lifecycle.

Imports remain ordinary `:imprint` text with the configured weights. They add no
human observations, readiness, source approvals or authority. Existing rows and
links in the selected agent's local partition remain intact. Legacy `default`
or shared-store rows are not reassigned, and local partitions add no tenant
dimension. Reimporting creates new trace IDs; it is not an idempotent event receipt.

The historical `legion/extensions/coldstart/runners/ingest` require spelling now
loads the same real compatibility mixin as the root entrypoint. Native
`runner_files` exclusion keeps that file out of runner/function registration,
generated subscriptions, HTTP routes and MCP discovery. It does not restore
module-level reader or writer methods. The legacy mixin below still refuses all
writes. A matching host command must call the instance with `store_traces: true`
for local ingestion;
preview, dry-run, source approval and revocation remain separate operations.
With that paired host, normal explicit-path `coldstart ingest PATH` commits local
Memory, while `coldstart preview PATH` and `ingest PATH --dry-run` store nothing.
This changes the prior preview-only normal-ingest mode. No daemon or older-host
HTTP write path is supported, and a local refusal never falls back to HTTP.

Upgrading Coldstart alone reads or rewrites no historical Memory rows. A configured
agent change detected during import stops further work and preserves completed writes; an unknown/default
selection is refused before opening storage. Previously imported data is neither
promoted into human evidence nor rewritten into a newly selected scope.

### Older LegionIO commands

LegionIO 1.9.52 extends a local object with the deprecated
`Legion::Extensions::Coldstart::Runners::Ingest` mixin. Requiring
`legion/extensions/coldstart` or the historical
`legion/extensions/coldstart/runners/ingest` preserves that calling convention for
`coldstart preview FILE` and `coldstart ingest FILE --dry-run`. Explicit
directory previews work for any directory other than the current working
directory. Older commands silently supply the working directory
when no path was given, so this mixin rejects that selection. The current
CLI accepts `preview .` as an explicit choice.

The mixin cannot store traces. Legacy import requests return
`success: false` and zero stored traces before the reader runs. Its methods
are available only on an extended object. The job loader cannot discover
them as runner functions. Direct module calls remain unavailable: older generic
Host task dispatch does not enforce the current local-only policy, even for a
preview. Require spelling compatibility does not claim that older-server or
historical module/write behavior is restored.

**Check the response body on 1.9.52.** Its `POST /api/coldstart/ingest`
handler returns HTTP 201 even when `data.success` is false and
`data.error` explains the rejection. That CLI can print a success banner
before rendering the error and exiting with status 1. The current endpoint
rejects path payloads with HTTP 422 and accepts only an approval or
revocation request for the verified owner.

## Settings

Configure `extensions.coldstart`. Changes apply on the next read and preserve
the underlying counts. The baseline and ramp must be positive integers with
a sum no greater than 2⁵³.

| Key | Default | Meaning |
|---|---:|---|
| `enabled` | true | Permit startup, accepted receipts and reference selection |
| `imprint_entropy_baseline` | 50 | Observations at the initial multiplier |
| `imprint_ramp_length` | 50 | Additional observations required to reach 1× |
| `imprint_max_multiplier` | 3.0 | Finite initial multiplier of at least 1 |
| `imprint_safety_bound_seconds` | 2592000 | Positive elapsed-time warning bound |
| `max_references` | 8 | Grants considered per decision, up to 32 |
| `max_candidates` | 3 | Matching documents returned per decision, up to 8 |
| `ingest.max_file_bytes` | 262144 | Bytes per preview file, up to 1048576 |
| `ingest.max_files` | 16 | Files per directory preview, up to 64 |
| `ingest.max_entries` | 512 | Directory entries visited, up to 2048 |
| `ingest.max_traces` | 512 | Candidates per preview, up to 4096 |
| `ingest.coactivation_limit` | 10 | Accepted traces linked per file/section on local import, from 0 to 10 |

An oversized or invalid preview returns no partial result. Direct calls to
`Legion::Extensions::Coldstart::Helpers::ClaudeParser.parse_document` also honor `ingest.max_traces`.
Pass a smaller nonnegative integer as `max_traces:` to reduce the remaining
allowance, including to zero. Omitting the argument, passing `nil` or passing
a larger integer keeps the configured limit. Other values raise `ArgumentError`.
The parser returns `nil` when the document exceeds the remaining allowance.
Empty input still returns an empty list.

For Markdown, `ingest.default_trace_type` accepts `semantic` (default), `procedural` or
`identity`. `ingest.confidence` defaults to 0.7. Under `ingest.sections`,
valence ranges from −1 to 1 and intensity from 0 to 1. The `hard_rules`
heading always has neutral valence and produces ordinary semantic candidates.
`coactivation_limit` bounds local imports to at most 45 coactivation increments
per section. Set it to 0 to skip linking. Previews never write traces or links.

## Development

```bash
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

## License

MIT
