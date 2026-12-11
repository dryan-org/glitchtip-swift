# glitchtip-swift

Sends macOS's own crash reports to [GlitchTip](https://glitchtip.com) (or any Sentry-compatible server). One Swift
package, Foundation only, no dependencies.

## What it does and does not do

- **Crashes only.** There is no general error capture, no breadcrumbs, no performance data.
- **No signal handlers and nothing inside the crashing process.** macOS writes a `<ProcessName>-<date>.ips` file to
  `~/Library/Logs/DiagnosticReports` after a process dies. The library finds the new ones for your app, turns each into
  a Sentry event and posts it.
- **Reported at the app's next start.** A crash cannot be sent while it is happening, so it goes out the next time the
  app launches and calls `sendNewReports()`.
- **Old crashes are never replayed.** The first call records a starting point and sends nothing. Later calls consider
  only reports after that point and no older than `maxAge` (7 days by default), newest first, at most 10 per call.
- **A report is retried until the server accepts it.** A 2xx answer marks it handled. A network failure or any other
  status leaves it for the next start. A report that cannot be parsed is skipped once, with an error in the summary.
- **Resending is harmless.** The event id is the report's incident id, so a repeat is a duplicate on the server, not a
  new issue.

## Add it

```swift
.package(url: "https://github.com/dryan-org/glitchtip-swift.git", from: "1.0.0")
```

```swift
.target(name: "MyApp", dependencies: [.product(name: "GlitchTip", package: "glitchtip-swift")])
```

macOS 13 or later. A sandboxed app cannot read `~/Library/Logs/DiagnosticReports`, so this is for apps that are not
sandboxed.

## Use it

Put the DSN in your Info.plist (for example under `GlitchTipDSN`) and call the reporter once at start:

```swift
import GlitchTip
import OSLog

@main
struct MyApp: App {
    init() {
        let log = Logger(subsystem: "com.example.app", category: "crash-reports")
        guard let dsn = Bundle.main.object(forInfoDictionaryKey: "GlitchTipDSN") as? String else {
            log.error("GlitchTipDSN is missing from Info.plist")
            return
        }
        Task {
            let summary = await CrashReporter(dsn: dsn, environment: "production")
                .sendNewReports(thenAgainAfter: .seconds(60))
            log.info("Crash reports: \(summary.sent) sent, \(summary.failed) failed, \(summary.skipped) skipped")
            for error in summary.errors { log.error("\(error, privacy: .public)") }
        }
    }
}
```

`sendNewReports(thenAgainAfter:)` sends now and once more after the delay. Use it for anything launchd restarts: macOS
takes a few seconds to write a report, so a single pass at start would miss the crash that caused the restart and it
would wait for the start after that. `sendNewReports()` is the single pass.

If the app lets the user turn sharing off, call `reset()` when they do and do not call `sendNewReports` while it is
off. Turning it back on then starts from that moment, as on a first run.

Neither send method throws or crashes the host. Every problem, including a bad DSN, ends up as a line in
`summary.errors`.

Defaults you can change on `CrashReporter.init`: `processName` and `bundleID` (reports are matched by
`<processName>-*.ips`, and a report whose bundle id differs is ignored), `environment`, `reportsDirectory`, `stateURL`
(default `~/Library/Application Support/<bundle id>/glitchtip-crash-reports.json`), `maxAge`, and `session`.

## What is sent

One Sentry event per crash, posted as an envelope to `<scheme>://<host>/api/<projectId>/envelope/`:

- the exception type and signal (for example `EXC_BAD_ACCESS`, `SIGSEGV: KERN_INVALID_ADDRESS at 0x...`) and the
  stack of the crashing thread, with image names, instruction addresses and source file and line when the report has
  them
- `release` as `<bundle id>@<version>+<build>` taken from the report, so a crash from an older build is attributed to
  that build
- macOS version and build, Mac model, CPU architecture, the app's name, bundle id, version and build
- the report's termination info and application-specific information (`asi`), under `extra`

## What is scrubbed or left out

- `/Users/<name>/` becomes `/Users/USER/` in every string and key sent.
- Not sent: the report's `crashReporterKey`, device identifier, boot session and sleep/wake UUIDs, code signing team
  id, register state, and the stacks of the other threads. Nothing identifying the machine or the user beyond the
  model and OS version.

## GitHub issues

The app's GlitchTip project is created with `just new-project <slug> <owner> <repo>` in `~/Code/glitchtip`, and mapped
to its repo with `just ops-glitchtip-add <slug> <owner>/<repo>` in `~/Code/infrastructure`. After that the issue
bridge files a GitHub issue in that repo for each new crash.

## Development

```zsh
just test    # swift test
just lint    # swift-format lint --strict
just format  # swift-format in place
```

Released under the Hippocratic License 3.0 (see `LICENSE.md`).
