# Contributing

## Development

Requires Xcode 26 or newer, which carries the Swift 6.3 toolchain the package is built with. The
package itself has no dependencies.

The linters are separate tools, installed once per machine:

```bash
brew install swiftlint swiftformat
```

## The two products

`ConfigDirector` is the SDK. `ConfigDirectorTesting` is the testing tools: the SDK's real client
over an in-memory connection a test controls, wrapped in the test client API a consumer's tests
use. The connection itself lives in the `ConfigDirector` target as `package` types, because it
implements the SDK's internal transport and telemetry protocols; the testing product names
`ServedValue` as `TestValue`, keeps the record of tracked events the connection hands it, and forwards
the controls. Only test targets link it, and both products always ship
together, since they are one package. Its conformance tests live in `ConfigDirectorTestingTests`
and reach the `package` symbols with a plain `import`.

## Building and testing

```bash
swift build
swift test
swiftformat .
swiftlint lint --quiet
```

Both linters read their configuration from the package root, so they need no arguments.
`swiftformat .` rewrites files in place; pass `--lint` instead to check without rewriting, which is
what a CI job should run.

`swift test` output is verbose enough to bury a failure. To see only what broke:

```bash
swift test 2>&1 | grep '✘'
```

Run a single suite or a single test with `--filter`, which takes a regular expression matched
against `SuiteName/testName`:

```bash
swift test --filter ConfigValueParserTests
swift test --filter truncatesAFloatServedToAnIntegerDefault
swift test --filter 'ConfigValueParserTests/rejects'
```

`swift build --build-tests` type-checks the test target without running it.

### Other platforms

The tests run on the macOS host only. The SDK also ships for iOS, tvOS, and watchOS, so a change
that touches anything platform-specific should be compiled for each of them:

```bash
swift build --sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -Xswiftc -target -Xswiftc arm64-apple-ios15.0
swift build --sdk "$(xcrun --sdk appletvos --show-sdk-path)" \
  -Xswiftc -target -Xswiftc arm64-apple-tvos15.0
swift build --sdk "$(xcrun --sdk watchos --show-sdk-path)" \
  -Xswiftc -target -Xswiftc arm64_32-apple-watchos8.0
```

These catch what the macOS build cannot, such as an API that is isolated to the main actor on one
platform and not another.

## Tests

Tests are written with [Swift Testing](https://developer.apple.com/documentation/testing), not
XCTest.

A test is only worth having if it fails when the behavior it covers breaks. Write it before the
implementation and watch it fail for the right reason; if it was written afterwards, break the
implementation on purpose, confirm that test — and not some unrelated one — fails, then put the
implementation back.

That check is not a formality. It is how we found that the watch-stream de-duplication test was
passing for the wrong reason: the stream buffers only the newest value, so it dropped the duplicate
emission before the test could observe it, and the test still passed with de-duplication removed
entirely.

Tests of the client cover it through its public API against a stubbed ConfigDirector server, with
nothing inside the SDK replaced: `StubURLProtocol` scripts the HTTP responses, and `ClientFixture`
gives each test a base URL of its own so a client still winding down cannot consume the response the
next test queued. Reach for a fake transport only for something the wire genuinely cannot express.

Subscribe before you start whatever produces. `client.events`, `client.evaluations` and
`client.values(for:)` register their subscriber when the stream is created, so one created inside a
task group can be registered after everything it was waiting for has already been published — and
then it waits forever. Bound every stream a test consumes with `withTimeout` or a `prefix`, so a
regression fails the run instead of hanging it.

Watch streams and event streams need particular care. `withTimeout` cancels the task it wraps, and
cancelling a task that is awaiting an `AsyncStream` terminates that stream, so a timeout cannot be
used to assert that nothing was emitted — the stream is dead afterwards either way. Collect the
whole sequence of emissions and assert on it instead.

## Locks

Shared mutable state is guarded by `Locked`, a small `NSLock` wrapper, rather than by actors. Two
constraints force that: `value(for:default:)` has to be callable from a synchronous SwiftUI `body`,
and `deinit` calls `close()` all the way down to the event source, which cannot `await`. The
language does fix the second one with `isolated deinit`, but that needs iOS 18.4 and the package
targets iOS 15. Revisit this if the deployment floor ever moves.

**Never call out while holding a lock.** Copy what you need out under the lock, let `withLock`
return, then do the work — that is why `handleConfigSet` collects its watchers under the lock and
calls `reevaluate()` afterwards, and why `close()` resumes its waiters outside.

Debug builds enforce this: `LockNesting` fails immediately, naming both call sites, if a thread
takes a second lock while it already holds one. Deadlock requires holding one lock while waiting for
another, so while no thread ever holds two, no wait-for cycle can form. `withLock` also takes a
non-`async` closure, so a lock can never be held across a suspension point.

`NSRecursiveLock` looks like a safer default here and is not: it lets a re-entrant call observe the
half-updated state a critical section exists to hide, so the same mistake that traps loudly in
tests today would instead produce intermittent wrong values in production.

## CI and the pre-push hook

[.github/workflows/ci.yml](.github/workflows/ci.yml) runs on every branch and pull request: build
and test, both linters, a compile for iOS, tvOS and watchOS, and a build of the sample app.

The same jobs run locally as a `pre-push` hook, in that order and with the same commands. Wire it
up once per clone:

```bash
git config core.hooksPath .githooks
```

It checks the working tree rather than the commits being pushed, so uncommitted changes are
included. Bypass it for a single push with `git push --no-verify`.

The cheap checks run first, so an unformatted file fails in seconds instead of after the platform
matrix. It needs SwiftLint and SwiftFormat on `PATH` and refuses to run without them, rather than
silently skipping a check CI will fail on.

CI lints with fixed versions, set with their SHA-256 checksums in the `env` of the Lint job in
[ci.yml](.github/workflows/ci.yml), so a new SwiftFormat or SwiftLint release cannot fail a push on
its own. Another version can flag code CI accepts or miss what CI flags, so the hook refuses to run
when `swiftformat --version` or `swiftlint version` differs from those pins. Homebrew installs only
the newest release; when it moves past a pin, move CI to that release by changing the version and
its checksum together, taking the checksum from the release's asset on GitHub, and fix what the new
release reports in the same change.

The documentation job is the odd one out: `xcodebuild docbuild` exits 0 even when a `` ``Symbol`` ``
link in a doc comment resolves to nothing — it renders the link as plain text and ships a page that
is quietly wrong. DocC records it only in a diagnostics file, so
[.github/scripts/check-docs-diagnostics.sh](.github/scripts/check-docs-diagnostics.sh) reads that
file and is what actually fails the build. Run the pair by hand with:

```bash
xcodebuild docbuild -scheme configdirector-swift-sdk-Package \
  -destination 'generic/platform=macOS' -derivedDataPath .docs-build -quiet
.github/scripts/check-docs-diagnostics.sh .docs-build
```

The package-wide scheme is the one to build: with two products, Xcode generates a scheme per
product as well, and each of those documents only its own. A doc comment in `ConfigDirectorTesting`
cannot link to a symbol of `ConfigDirector` with a `` ``Module/Symbol`` `` reference, because DocC
builds each product on its own; write the name as plain code instead.

## Sample apps

[Samples/ConfigDirectorSample.xcodeproj](Samples/ConfigDirectorSample.xcodeproj) holds four apps:
`ConfigDirectorSample` for iOS and iPadOS, `ConfigDirectorSampleMac` for macOS,
`ConfigDirectorSampleTV` for tvOS, and `ConfigDirectorSampleWatch` for watchOS. See
[Samples/README.md](Samples/README.md) for how to point them at your own ConfigDirector project.

### Building them against this checkout

The project depends on the *published* package — `https://github.com/ConfigDirector/configdirector-swift-sdk.git`
from `1.0.0` — because that is what someone adding the SDK to their own app writes, and a sample
that reads differently from the documented setup is a sample that teaches the wrong thing. Opening
the project on its own therefore builds the released SDK, not your working tree.

[Samples/ConfigDirectorSample-Local.xcworkspace](Samples/ConfigDirectorSample-Local.xcworkspace) is
what bridges the two. It contains the sample project *and* this repository's package root, and a
local package in a workspace takes precedence over a remote dependency with the same identity — so
the same targets, unmodified, compile against `Sources/` instead of a tag. Nothing is fetched. That
is the workspace CI and the pre-push hook build, which is what keeps a breaking API change failing
here rather than reaching someone's app.

The override depends on the name of the folder this repository is checked out into. Swift Package
Manager identifies a local package by its folder name and a remote one by the last component of its
URL, so the two only count as the same package when the folder is called
`configdirector-swift-sdk`, which is what `git clone` and CI's checkout produce. In a folder with
another name package resolution fails with "unable to override package 'configdirector-swift-sdk'
because its identity 'configdirector-swift-sdk' doesn't match override's identity (directory
name)".

Work on the SDK through the workspace; open the bare project only to check what a consumer gets.

```bash
open Samples/ConfigDirectorSample-Local.xcworkspace   # samples + this checkout
open Samples/ConfigDirectorSample.xcodeproj           # samples + the released SDK
```

Building them needs no SDK key — without one each app says so and runs anyway. The iOS scheme
also has a hosted unit-test bundle, `ConfigDirectorSampleTests`, which links `ConfigDirectorTesting`
while the app links `ConfigDirector`; building it for testing is what proves the two can coexist in
one process. It depends on the released package having the product, so it resolves in the bare
project only once a release ships `ConfigDirectorTesting`; the workspace builds it against this
checkout either way.

```bash
xcodebuild -workspace Samples/ConfigDirectorSample-Local.xcworkspace \
  -scheme ConfigDirectorSample -destination 'generic/platform=iOS Simulator' build-for-testing

xcodebuild -workspace Samples/ConfigDirectorSample-Local.xcworkspace \
  -scheme ConfigDirectorSampleMac -destination 'generic/platform=macOS' build

xcodebuild -workspace Samples/ConfigDirectorSample-Local.xcworkspace \
  -scheme ConfigDirectorSampleTV -destination 'generic/platform=tvOS Simulator' build

xcodebuild -workspace Samples/ConfigDirectorSample-Local.xcworkspace \
  -scheme ConfigDirectorSampleWatch -destination 'generic/platform=watchOS Simulator' build
```

The workspace overriding the dependency is easy to believe and worth confirming after a change to
either file: break something in `Sources/ConfigDirector` on purpose, build the workspace, and check
that the compile error names a file under `Sources/`. A build that succeeds is a build that
resolved the tag instead.

Building `ConfigDirectorSampleTV` needs the tvOS platform installed (`xcodebuild -downloadPlatform
tvOS`). Having the tvOS SDK is not enough — without the platform, xcodebuild reports no eligible
destination even for `generic/platform=tvOS`, though `swift build --sdk appletvos` still works, so
the SDK's own tvOS job in the matrix above is unaffected.

Two target settings are load-bearing and not obvious, because both fail past the build rather than
in it. `ConfigDirectorSampleWatch` sets `INFOPLIST_KEY_WKWatchOnly` — a single-target watch app
without it builds clean and is then rejected at install for naming no companion app.
`ConfigDirectorSampleMac` sets `ENABLE_OUTGOING_NETWORK_CONNECTIONS` — a sandboxed Mac app without
it builds and launches, and every request it makes fails.

The `.xcodeproj` is written by hand rather than generated, so it needs no extra tooling to open. It
uses file-system-synchronized groups, which means adding or removing a source file under any of
`Samples/ConfigDirectorSample`, `Samples/ConfigDirectorSampleMac`, `Samples/ConfigDirectorSampleTV`,
`Samples/ConfigDirectorSampleWatch`, `Samples/ConfigDirectorSampleTests` or `Samples/Shared` does not
touch the project file at all.
`Samples/Shared` belongs to all four targets: it holds everything that calls the SDK, leaving each
app only its entry point and its own layout.

## Releasing

Swift Package Manager resolves a version straight from a git tag, so the tag *is* the release —
there is no artifact to upload and no registry to push to.

1. Rename the `## [Unreleased]` heading in [CHANGELOG.md](CHANGELOG.md) to
   `## [X.Y.Z] - YYYY-MM-DD`, and start a fresh empty `## [Unreleased]` above it.
2. Bump `sdkVersion` in
   [Sources/ConfigDirector/Internal/Constants.swift](Sources/ConfigDirector/Internal/Constants.swift)
   to match.
3. Commit both, tag that commit `vX.Y.Z`, and push the tag.

A major bump needs one more edit: the samples' project pins the SDK `upToNextMajorVersion` from
`1.0.0`, so it follows every `1.x` on its own and stops at `2.0.0`. Raise `minimumVersion` in
[Samples/ConfigDirectorSample.xcodeproj/project.pbxproj](Samples/ConfigDirectorSample.xcodeproj/project.pbxproj)
and refresh the `Package.resolved` beside it. CI will not catch a stale pin — it builds the
workspace, which never resolves the requirement at all.

[.github/workflows/release.yml](.github/workflows/release.yml) does the rest: it checks the tag
against `Constants.sdkVersion` and against CHANGELOG.md, runs the whole CI workflow — the same jobs
a branch push runs, via `workflow_call` rather than a second copy of the matrix — and only then
creates the GitHub release, using that changelog section as the notes. A tag with a hyphen in it
(`v1.0.0-rc.1`) is published as a prerelease.

Both checks run first because they are the cheapest jobs and the ones most likely to fail:

```bash
.github/scripts/check-release-version.sh v1.2.0
.github/scripts/changelog-section.sh 1.2.0
```

The version check exists because `Constants.sdkVersion` is sent to the server with every telemetry
batch. A release tagged `v1.2.0` whose code reports `1.1.0` produces telemetry that cannot be
attributed to what anyone actually installed, and nothing else in the build would notice. The
changelog check exists because the notes are read from that section — forgetting to stamp the
heading would otherwise ship a release with no notes at all.
