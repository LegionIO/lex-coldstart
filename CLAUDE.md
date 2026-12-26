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
- Accepted events use a unique opaque digest inside the owner's transaction.
  Read progress through the local models. Never cache an uncommitted count.
  Preserve published migrations and add a new one for schema changes.
- `Legion::Extensions::Coldstart::Helpers::Imprint.relationship` derives calibration from the selected
  relationship's accepted observations. Never use an installation count,
  elapsed time, references or idle ticks as evidence for a person.
- `Legion::Extensions::Coldstart::Helpers::Reference.candidates` takes fresh, explicitly approved sources
  from the owner and returns only opaque identifiers and match counts.
  Authorization and any later learning belong to the host.
- `Legion::Extensions::Coldstart::Ingest.new` handles local, bounded, explicit Markdown previews. Keep file
  readers off callable runner modules. The parser accepts text only and
  grants no operational authority or shared storage.

## Verification

Run the full RSpec and RuboCop commands in the workspace instructions. Use
isolated local SQLite databases, synthetic documents and a synthetic HOME.
Confirm rollback, duplicate delivery, verifier withdrawal, source isolation
and an actual Once job with the host's actor and runner builders.
