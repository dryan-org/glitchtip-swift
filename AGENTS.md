# Agent Instructions

glitchtip-swift is a dependency-free Swift package (Foundation only) that sends macOS crash reports (`.ips` files in
`~/Library/Logs/DiagnosticReports`) to GlitchTip as Sentry events. Crashes only, reported at the app's next start. It
is public, so nothing private goes in the repo, fixtures included.

## Layout

- `Sources/GlitchTip/`: `CrashReporter.swift` is the only public surface (`CrashReporter`, `CrashReportSummary`,
  `GlitchTipSDK`). Everything else is internal and pure where it can be: `DSN`, `CrashReport` (parsing),
  `EventBuilder`, `Envelope` and `Transport`, `ReportSelection` (what to send), `CrashState` (baseline and handled
  ids).
- `Tests/GlitchTipTests/`: swift-testing. `Fixtures/Example-crash.ips` is a hand-made, sanitized report. Upload tests
  use a `URLProtocol` stub keyed by host, so they run in parallel.
- `VERSION` and `GlitchTipSDK.version` must match; a test checks it.

## Rules

- Foundation only. No dependencies, no `unsafeFlags`. Ask before adding either.
- `sendNewReports()` never throws and never crashes the host. Every problem becomes a string in
  `CrashReportSummary.errors`; do not swallow errors.
- No force unwraps, no `try!`, no `fatalError` outside tests.
- Parse reports leniently: a missing or oddly typed field leaves that part out of the event, it does not reject the
  report.
- Everything sent goes through `PathScrubber`. Never send `crashReporterKey`, device or sleep/wake UUIDs, or anything
  else that identifies the machine or user. Never commit a real crash report, even trimmed.
- No em dashes or en dashes anywhere (code, comments, docs). CI checks.
- Doc comments explain why, not what. No comments in the justfile beyond the one-line recipe docs.
- `just lint` (swift-format, strict), `just test` and `swift build -c release` must pass. CI job name is `ci / build`
  and it runs on a GitHub-hosted runner, never a self-hosted one (public repo).

## Release

Bump `VERSION` and `GlitchTipSDK.version` together, merge through a PR, then tag `v<version>` at the merge commit.
