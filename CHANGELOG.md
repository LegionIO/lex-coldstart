# Changelog

## [0.1.17] - 2026-12-31
### Changed
- Use genuine named Local models through Legion Data 1.11.24 without passing database connections or datasets between business owners. Preserve both existing migration identities.
- Record accepted event receipts and observation increments as separate confirmed operations. A duplicate is an explicit no-op with no new count evidence; a failed count retains its receipt and reports incomplete without retry or compensation.
- Import prepared Memory traces and section links individually through the published Memory 0.2.27 store API. Preserve confirmed progress, original IDs and unknown outcomes on failure, without a Coldstart batch transaction or rollback claim.
- Clear verifier registration at the existing owner reset entry. Preserve the local lifecycle, instance-default previews, legacy write refusal and runner-file exclusion.
- Remove private helper visibility and redundant lint suppressions without adding runner operations; preserve positional helper signatures and accept additional keyword context.

## [0.1.16] - 2026-12-31
### Fixed
- Restore the historical `legion/extensions/coldstart/runners/ingest` require spelling by loading the existing real compatibility mixin. Exclude that file from native runner discovery before registration.
- Preserve the instance-only legacy preview/write-refusal boundary. No module-level reader, writer, generated job, HTTP route or MCP tool is restored; direct module and older-server behavior compatibility remain held.

## [0.1.15] - 2026-12-31
### Fixed
- Report unknown counts after a completed local import loses its outer COMMIT acknowledgement, even when Sequel emits a rollback notification. Preserve zero counts for the verified pre-commit rollback paths; never retry an uncertain import automatically.

## [0.1.14] - 2026-12-31
### Added
- Allow explicit `store_traces: true` on local `Ingest` instances to commit a bounded document batch and section coactivations through Memory's agent-scoped local SQLite APIs. The default remains preview.
- Require a genuine selected or configured agent ID, report terminal commit or rollback accurately, and close only a local connection opened by the import. Missing Memory or unavailable local storage never selects a shared backend.

### Compatibility
- Keep the legacy mixin unable to write and leave the removed runner file and module-level API unavailable. Local imports retain ordinary `:imprint` attribution and add no human observations or approvals.

## [0.1.13] - 2026-12-31
### Fixed
- Preserve each concurrent manual observation in process-local bootstrap state while retaining live verifier withdrawal checks.
- Report containment-check exceptions at warning level through the native exception helper and accept additional keyword context in the receipt store.

## [0.1.12] - 2026-12-31
### Fixed
- Compile SQLite against Ruby 4.1 preview ABIs during development and CI so local persistence checks run with a compatible native extension. Stable Ruby resolution and runtime requirements are unchanged.

## [0.1.11] - 2026-12-27
### Fixed
- Scope the runner definition lint directive to its guarded declaration block so current RuboCop validates discovery without changing the registered operations.

## [0.1.10] - 2026-12-26
### Fixed
- Accept previews under symlinked platform prefixes while rejecting symlinked aliases and containing directory traversal against the resolved root.
- Reject stale in-memory reads after a local database connects and prevent verifier-withdrawn in-memory restarts from publishing.
- Register runner definitions when the host discovers Coldstart after a standalone client loaded first.

### Changed
- Move receipt persistence into `Legion::Extensions::Coldstart::ReceiptStore` and let `preview_ingest` own bounded file reads.

## [0.1.9] - 2026-12-24
### Fixed
- Apply `extensions.coldstart.ingest.max_traces` to direct Markdown parsing. A caller can reduce the remaining allowance to zero. Larger values cannot expand it. Negative or noninteger counts raise `ArgumentError` before parsing.

## [0.1.8] - 2026-12-22
### Added
- Log live verification, calibration decisions, observation replay, reference selection and local previews with operation timings and warnings for blocked writes or rejected previews.
- Verify live containment, authority and privacy controls at startup and on status reads. Reconnecting local storage requires fresh verification, and replacing the verifier during a write cancels activation. The local Once actor runs through the job engine without a subscription or downstream work.
- Record each accepted installation event once using an opaque receipt in the owner's local transaction. Repeated startup and retries retain the original window.
- Report relationship calibration independently and select bounded, attributed evidence from the current owner's approved references.

### Changed
- Move file previews from `Runners::Ingest` to the local `Legion::Extensions::Coldstart::Ingest.new` API. Update the host CLI and API together with this release. Previewing Markdown cannot write to shared Memory or establish firmware, human consent or direct experience.
- Keep manual counting and force restart on the explicit local client. Disable automatic subscriptions, HTTP routes and tool discovery for installation operations.

### Compatibility
- Retain bounded, explicit previews for older LegionIO commands that extend a local object with the deprecated `Runners::Ingest` mixin. Reject unscoped writes and implicit working-directory scans with an upgrade message. The mixin has no callable job, HTTP route, subscription or tool.
- LegionIO 1.9.52 returns HTTP 201 even for a rejected import. Check `data.success` and upgrade the host to use the current owner approval endpoint.

## [0.1.7] - 2026-12-19
### Added
- `Helpers::Imprint.initiative_context` reports the relationship's calibration stage and remaining uncertainty for goal selection. Only accepted observations advance the stage.

### Changed
- Configure the observation baseline, ramp length, peak multiplier and elapsed-time warning under `extensions.coldstart`. Defaults preserve the 100-observation window and 3× peak.
- Derive calibration and progress from stored observations under the current settings. Initiative uncertainty uses only the accepted observations supplied for the relationship.
- Register Coldstart defaults before standalone use and preserve partial overrides across settings reloads.
- Save the shared bootstrap through the local model in Legion Data 1.11.12. Return each observation's own count, including under concurrent calls, and propagate write failures before updating in-memory state.
- Use the same imprint window for ingestion and the client. Report runner success explicitly and only link accepted traces from the same document section.
- Configure the fallback trace type, confidence, section weights and link limit under `extensions.coldstart.ingest`. Firmware keeps full confidence and neutral valence.
- Remove the unused self-play iteration placeholder. The imprint helper creates no observations.

## [0.1.6] - 2026-12-18
### Added
- `Legion::Extensions::Coldstart::Helpers::Imprint.initiative_uncertainty` measures the remaining imprint window from one relationship's accepted observations. It never advances shared bootstrap state.

## [0.1.5] - 2026-07-15
### Changed
- Shared Bootstrap singleton, interaction-denominated imprint window replacing wall-clock

## [0.1.4] - 2026-04-03

### Changed
- add idempotency guard to `begin_imprint` (no-op if already started, unless `force: true`)
- add specs for `begin_imprint` idempotency and force-reset behavior

## [0.1.3] - 2026-03-30

### Changed
- update to rubocop-legion 0.1.7, resolve all offenses

## [0.1.2] - 2026-03-26

### Changed
- Migrate from lex-memory to lex-agentic-memory for trace storage
- `memory_available?` and `memory_runner` now reference `Legion::Extensions::Agentic::Memory::Trace::Runners::Traces`

## [0.1.1] - 2026-03-22

### Added
- `spec/legion/extensions/coldstart/actors/imprint_spec.rb` (5 examples) — tests for the Imprint actor (Once)

### Changed
- Add legion-* sub-gems as runtime dependencies (legion-cache, legion-crypt, legion-data, legion-json, legion-logging, legion-settings, legion-transport)
- Replace direct `Legion::Logging.info/debug/warn` calls with injected `log` helper in runners/coldstart.rb and runners/ingest.rb
- Update spec_helper with real sub-gem helper stubs (removes Legion::Logging stub, adds Helpers::Lex with all 7 helper modules)

## [0.1.0] - 2026-03-13

### Added
- Initial release
