# lex-coldstart

Read the workspace `AGENTS.md`, `docs/legionio-standards.md` and
`docs/legionio-job-engine-standards.md`. The current version is in
`lib/legion/extensions/coldstart/version.rb`. See the README for upgrade
instructions, supported APIs and configuration limits.

## Ownership

- `Actor::Imprint` is a literal `Once` job. It targets
  `Legion::Extensions::Coldstart::Runners::Coldstart.begin_imprint` through the normal runner path.
  Automatic subscriptions, HTTP routes and tool discovery stay disabled.
- `Legion::Extensions::Coldstart::Helpers::Bootstrap` owns only installation state. The host installs a
  verifier for live containment, human authority and privacy controls.
  A saved flag, job payload or Markdown heading cannot establish readiness.
- Accepted events use a unique opaque digest for an insert-once receipt, followed
  by a separate count update. A duplicate adds no count; a failed or uncertain
  count update leaves the receipt in place and reports an unknown count. Read progress
  through the local models. Preserve published migrations and add a new one for
  schema changes.
- `Legion::Extensions::Coldstart::Helpers::Imprint.relationship` derives calibration from the selected
  relationship's accepted observations. Never use an installation count,
  elapsed time, references or idle ticks as evidence for a person.
- `Legion::Extensions::Coldstart::Helpers::Reference.candidates` takes fresh, explicitly approved sources
  from the owner and returns only opaque identifiers and match counts.
  Authorization and any later learning belong to the host.
- `Legion::Extensions::Coldstart::Ingest.new` defaults to bounded Markdown previews. Only an explicit
  `store_traces: true` instance call may commit through Memory 0.2.27's native agent-scoped local APIs.
  Parse the whole batch before opening storage. Require a valid non-default agent,
  flush each trace and link through Memory's native store, and preserve confirmed
  progress and pending IDs on failure. There is no Coldstart batch transaction.
  Close only a handle opened by this invocation. Never select a default/shared backend.
  Keep readers and writers off callable runner modules; the legacy mixin always refuses writes.
  Imports remain ordinary attributed text and earn no observations, human authority or approvals.
- The historical `runners/ingest` require loads the same existing compatibility mixin.
  `self.runner_files` excludes that exact file before native registration. Keep its
  methods instance-only; no module reader/writer or older-server permission is inferred.

## Verification

Run the full RSpec and RuboCop commands in the workspace instructions. Use
isolated local SQLite databases, synthetic documents and a synthetic HOME.
Confirm partial and uncertain write outcomes, duplicate delivery, verifier
withdrawal, source isolation and an actual Once job with the host's actor and
runner builders.
