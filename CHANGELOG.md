# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
follows [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Releases take their notes from this file, so the section for a version has to exist before that
version can be tagged. See [Releasing](CONTRIBUTING.md#releasing).

## [Unreleased]

## [1.14.0] - 2026-12-30

### Changed

- `EvaluationReason` gains `prerequisiteNotMet`: a config's not-met value was returned because the
  context does not meet the config's prerequisites. Only server SDKs report it, and this SDK reports
  `foundMatch` for every value ConfigDirector evaluated for it, but a `switch` over every
  `EvaluationReason` needs a case for it. The Swift OpenFeature provider 1.5.0 and 1.6.0 have such
  a `switch` and do not compile against this version, so upgrade the provider along with the SDK.

## [1.13.0] - 2026-12-15

### Changed

- The SDK now computes the ids it reports to ConfigDirector for in-code default values, and the
  digest of the client SDK key it keeps with the values on the device, with SHA-384 instead of
  SHA-256. The key the values are kept under in the app's `UserDefaults` changes with the digest.
  The entry kept under the former key is neither read nor removed, so an app that starts without a
  network on its first start after the upgrade serves in-code default values until it connects
  once; an entry kept by a `CachingProvider` of your own carries the former digest and is removed
  as unreadable, with the same effect. ConfigDirector resolves ids reported under either algorithm,
  so nothing changes in what you call or in the values served.
- `ConfigEvaluation.valueID` of a value served in offline mode or by the test client
  (`ConfigDirectorTesting`) is now derived from the value's SHA-384 digest instead of its SHA-256
  digest, so it differs from the id an earlier version gave the same value. The OpenFeature provider
  reports this id as the variant of a value served without a variation, so that variant changes
  too. A test that compares either with a fixed string needs the new id.
- A telemetry report is now bounded at 10,485,760 bytes, the most ConfigDirector accepts, the same
  way the other ConfigDirector SDKs bound their reports: a report fills up with the tracked events
  first, then the evaluations, and the evaluations that do not fit are dropped at that flush and
  counted in the report's dropped counts, with one warning per report naming how many were left out.
  A report of this SDK holds at most 1,000 tracked events and 1,000 evaluations, so in practice it
  stays under the limit and is sent as before; the bound is a safeguard.
- A streaming connection or a poll that ConfigDirector rejects, meaning it answers with a 4xx status
  other than 429 such as a 401 for a client SDK key it does not accept or a 404, no longer ends the
  connection for the life of the client. The client now keeps retrying on a rejection schedule whose
  steps are 1, 2, 4, 8, 16 and 32 minutes, then 60 minutes every time, counted by the rejections in a
  row, and it starts over at the first step once a connection or a poll succeeds. Each wait is a
  random length between half its step and the whole step. In polling mode the next poll after a
  rejected one waits the longer of the polling interval and the rejection wait, and polling returns to
  its interval once a poll is accepted. When a retry is accepted the client becomes ready and
  `ClientEvent.ready` is published, so an app recovers without a restart once the cause is repaired.
- The first rejection in a row is reported as before: `initialize(context:)` returns at once with the
  client not ready, `isInitializing` turns `false`, and an error is logged. The logged error now
  names the status and the next wait, for example 'The connection was rejected: Connection failed
  with status: 401. The client will try again in 45 seconds. (HTTP 401)'; in polling mode it still
  carries ConfigDirector's answer in parentheses after the status. Each later rejection in a row logs
  one warning naming the next wait; a rejection that follows a successful connection is reported in
  full again. Calling `initialize(context:)` again, `updateContext(_:)` or `resumeNetwork()` tries at
  once, and a rejection of that attempt is reported in full and counts as the next rejection in a row.
- A rejected `initialize(context:)` or `updateContext(_:)` now takes its context on, as a call that
  timed out already takes it on: `context` returns the new context, `ClientEvent.contextUpdated` is
  published, and the retries and `resumeNetwork()` carry it. Before, the client kept the previous
  context.
- The warning logged when `initialize(context:)` or `updateContext(_:)` times out now reads 'The
  client will continue to retry. Configs will return the default value until the connection
  succeeds.', where it said the client would retry as long as no fatal errors were detected.
- A telemetry report that ConfigDirector rejects, meaning it answers with a 4xx status other than 413
  and 429, no longer ends telemetry for the life of the client. The client now pauses telemetry for
  the wait of the same schedule, counted by the rejected reports in a row: it discards the telemetry
  it holds, collects and sends nothing during the pause, then collects again and reports one flush
  interval after the pause ends. The count starts over once a report is accepted. Evaluations and
  tracked events during a pause are not reported and are not counted as dropped. Each rejected report
  logs one warning naming the pause, for example 'A telemetry report was rejected with status 401.
  Telemetry is paused for 45 seconds.' A report rejected while the client is closing logs the warning
  without a pause.

## [1.12.0] - 2026-11-25

### Changed

- `initialize(context:)` and `updateContext(_:)` now ignore a context over the context size limits
  instead of sending it: an `id` or a `name` longer than 256 characters, counted as Unicode code
  points, or `traits` over 64 KB once written as JSON (65,536 bytes in UTF-8). Such a context is
  ignored as a context with an invalid context kind is: the call completes and the client connects as
  if no context was given, so `client.context`, `ClientEvent.contextUpdated` and
  `ConfigEvaluation.context` are `nil` afterwards and `resumeNetwork()` reconnects without a context.
  The SDK logs one error that names the limit, and telemetry counts each ignored context by the limit
  it is over, never its id, name or traits. A context with an invalid context kind is reported for its
  context kind, whatever its size. ConfigDirector already ignores such a context when it arrives, so
  the values served do not change; the client now stops sending it.
- The test client (`ConfigDirectorTesting`) records an empty context in `contextUpdates` for an
  `initialize` or `updateContext` whose context is over the context size limits, since the client
  connects without it.

## [1.11.1] - 2026-11-23

### Fixed

- In polling mode, a response to `initialize`, `updateContext` or `resumeNetwork()` that arrives after
  the app paused the network or closed the client is now ignored. Before, after a pause, by
  `pauseNetwork()` or by the app going to the background, the client became ready and emitted `ready`
  and `configsUpdated` while paused, and kept the late values on the device. Now it stays paused and
  not ready: the call that was waiting for that response returns once its timeout runs out, with the
  usual timeout warning, and the next `resumeNetwork()`, such as the app coming back to the
  foreground, fetches the values again. After `close()`, a late response no longer changes what
  `value(for:)` returns or what is kept on the device.

## [1.11.0] - 2026-11-06

### Added

- `evaluate` and the `evaluations` stream now carry `variation`: the `id` and `name` of the variation
  that was served. It is `nil` when the config has no variations or the in-code default value is
  returned, and an unnamed variation has a `nil` `name`. The new `Variation` type is public.
- `track(_:options:)` on the client reports to ConfigDirector that something happened for the current
  context, such as a completed checkout, so ConfigDirector can show it on the live feed and count it
  for each variation of a running experiment. `options` is a `TrackOptions` with a `value`, an `Int`, a
  `Double` or a `Decimal` such as an amount of money, a count or a duration, and `details`, a
  dictionary whose values are strings, numbers, booleans, dates, `nil`, or nested dictionaries and
  arrays. A `Decimal` is sent with every digit it holds. The new `TrackOptions`, `TrackedEventValue`,
  `TrackedEventDetails` and `TrackedEventDetailValue` types are public.
- An event counts for an experiment only when the client's context has an `id`, the one the
  experiment's config was evaluated for. Before the client has a context, or for a context without an
  `id`, the event is still reported. An event for a context marked `isAnonymous` goes without its `id`.
- Tracked events are sent with the next telemetry batch, at most 1,000 per batch; events beyond that
  are not reported. An event whose name does not have 1 to 150 characters is not reported. Details with
  more than 20 top-level keys or larger than 1 KB as JSON, and a `value` that is not a finite number,
  are left out and the event is still reported. Each of these logs one warning per telemetry batch. A
  date inside details is sent as ISO 8601 text and a number that is not finite as `null`. `track` does
  nothing in offline mode.
- The test client from `ConfigDirectorTesting` records the events the code under test tracked in
  `testClient.trackedEvents`, in call order, as `TrackedEvent(name:context:value:details:)`. An event
  whose name the SDK would not report is not recorded, a value or details the SDK would leave out are
  missing from the record, and details hold what the SDK sends, so a date is its ISO 8601 text. The
  limit of 1,000 events per telemetry batch does not apply to the record. `replaceValues` leaves it
  alone, so a shared test client clears it with
  `testClient.trackedEvents.removeAll()`. The new `TrackedEvent` type is public in
  `ConfigDirectorTesting`.

### Changed

- The evaluation counts the SDK sends to ConfigDirector now say which variation was served, and which
  percentage rollout and share served it, so ConfigDirector can count the contexts each variation of
  an experiment reached. This holds for values kept on the device as well; values kept by an earlier
  version carry none of this until live values arrive.
- `EvaluationReason` gains `rolloutSkippedNoIdentifier`. Only server SDKs report it and this SDK never
  returns it, but a `switch` over every `EvaluationReason` needs a case for it. The Swift OpenFeature
  provider up to 1.5.0 has such a `switch` and does not compile against this version, so upgrade the
  provider along with the SDK.
- A JSON config whose value is valid JSON but does not decode into the type you read it as now
  evaluates with the reason `typeMismatch`, as a value of another type does in the JavaScript and
  Flutter SDKs. Before, it evaluated with `invalidJSON`, which now means the value is not valid JSON.
  You still receive the in-code default value.

### Fixed

- A telemetry report larger than ConfigDirector accepts is now discarded with a warning, and the next
  report is still sent. Before, the SDK stopped sending telemetry until the app restarted.

## [1.10.1] - 2026-11-01

### Fixed

- In polling mode, `updateContext(_:)` and `resumeNetwork()` now always get the values for their
  context. Before, when no config had changed since the client last got values, `updateContext(_:)`
  kept serving the previous context's values under the new context until a config changed, and
  returned at its timeout with a timeout warning. After `resumeNetwork()`, or the app coming back to
  the foreground, `isReady` stayed false, with a timeout warning, until a config changed. Each
  `updateContext(_:)` and `resumeNetwork()` now downloads the full set of configs, as `initialize`
  already did, and publishes `configsUpdated` with every config's key.

## [1.10.0] - 2026-10-27

### Added

- An `evaluate` read that returns a config's value together with the reason it was served and its
  value ID, the same evaluation the `evaluations` stream reports.

### Fixed

- The values the client keeps on the device, in the app's `UserDefaults` or a `CachingProvider` of
  your own, no longer include the client SDK key, only its SHA-256 digest. Values kept by an earlier
  version are removed without a warning on the first start after the upgrade, so that start serves
  in-code default values until live values arrive.

## [1.9.1] - 2026-10-25

### Changed

- The client now sends its instance ID with telemetry, the same ID it connects with, so
  ConfigDirector can tell which app install the telemetry came from.

## [1.9.0] - 2026-10-23

### Added

- The client keeps the last values it received from ConfigDirector in the app's `UserDefaults` and
  serves them on the next launch of the same context until live values arrive, so an app opened
  without a network shows the values ConfigDirector last sent instead of the in-code default values.
  Every evaluation served this way carries the new evaluation reason `EvaluationReason.cached`, with
  `isDefaultValue` false; a `switch` over every `EvaluationReason` needs a case for it. The client is
  not ready while it serves them: `isReady` stays false, `isInitializing` stays true, `initialize`
  still waits for live values or its timeout, and `ready` is published when live values arrive. The
  new `ClientEvent.cachedValuesLoaded` is published when the kept values are loaded, followed by
  `configsUpdated` with their keys; a `switch` over every `ClientEvent` needs a case for it. The new
  `ConfigDirectorClientOptions.caching`, a `CachingOptions`, turns this off with `enabled: false` or
  replaces the store with a `CachingProvider` of your own (`read`, `write`, `remove` and `sizeLimit`
  in bytes); the default store keeps the entry under a key derived from the client SDK key with a
  size limit of 256 KB, above which nothing is kept. Nothing is kept in `ConnectionMode.offline`,
  and the test client in `ConfigDirectorTesting` keeps nothing.
- Offline mode: `ConnectionOptions(mode: .offline, values: ["new-checkout": true, "max-items": 20])`
  serves the given values to every context without connecting to ConfigDirector. The client is
  ready as soon as `initialize` is called, with `ready(.initialization)` published once, and sends
  nothing, so the app is invisible to the dashboard. With no `values`, every config returns its
  in-code default value with the `configStateMissing` reason. `updateContext` takes the new context
  at once and changes no value, `pauseNetwork` and `resumeNetwork` do nothing, and `pollingInterval`,
  `timeout`, `baseURL` and `pausesWhileBackgrounded` have no effect.
- `ServedValue`, the type of an offline value, in the `ConfigDirector` product: a boolean, integer,
  float, string, object or array, usually written as a literal.
- `ConfigDirectorClient(options:)` creates an offline client without a client SDK key; a blank key
  passed to `init(clientSDKKey:options:)` is accepted in offline mode too. Outside offline mode both
  still throw `missingClientSDKKey`.
- `ConfigDirectorError.valuesRequireOfflineMode`, thrown when `values` is given in `.streaming` or
  `.polling` mode, and `ConfigDirectorError.invalidOfflineValue(key:)`, thrown for a blank key or a
  number that is not finite, both when the client is created, so a test run with a wrong value fails
  instead of running on in-code default values.

### Changed

- `TestValue` in `ConfigDirectorTesting` is now a typealias of `ServedValue`. Existing tests compile
  unchanged.
- The instance ID the SDK stores in the app's `UserDefaults` now lasts for the life of the install,
  instead of being replaced six hours after it was created, so a person using the app without a
  context ID counts as one monthly active user a month. An instance ID stored by an earlier version
  is kept.

## [1.8.0] - 2026-10-14

### Added

- A context can now carry a context kind, such as `device` or `organization`, passed as
  `ConfigDirectorContext(id:kind:name:traits:isAnonymous:)` and read back as
  `ConfigDirectorContext.kind`. Leaving it out, or passing `nil`, means `user`, as before, and
  `kind` then reads `nil`. A context kind has 1 to 64 characters, using only lowercase ASCII
  letters, digits, `-` and `_`, and is sent exactly as given. Equality includes it, so a context
  without a context kind and one with context kind `user` are not equal, though both are evaluated
  as `user`. Existing call sites compile unchanged.
- `initialize(context:)` and `updateContext(_:)` ignore a context whose context kind is invalid.
  They log an error each time, stop using the previous context, and evaluate configs as if no
  context was given, so `client.context`, `ClientEvent.contextUpdated` and
  `ConfigEvaluation.context` are `nil` afterwards and `resumeNetwork()` reconnects without a
  context. Creating the context never fails because of its context kind. Telemetry counts each
  ignored context with its context kind, never its id, name or traits.
- The test client (`ConfigDirectorTesting`) records an empty context in `contextUpdates` for an
  `initialize` or `updateContext` whose context has an invalid context kind, since the client
  connects without it.

### Changed

- The client keeps its instance ID across app launches. It is stored in the app's standard
  `UserDefaults` and reused for six hours from the moment it was generated, so an app reopened
  within that window continues the same client session instead of starting a new one. After six
  hours, or when the stored ID is unusable, a new one is generated and stored. The ID lives only in
  the app's own container: an uninstall discards it, and extensions do not share it. When it cannot
  be read or stored, the client uses one for this launch only and tells the server so.

### Fixed

- Building the SDK for watchOS with Xcode 27 no longer fails with "main actor-isolated default
  value in a nonisolated context".

## [1.7.0] - 2026-10-01

### Added

- The `ConfigDirectorTesting` product, for testing the code that reads configs:
  `makeTestClient(values:timeout:logger:)` returns a `TestClient` whose `client` is the SDK's real
  `ConfigDirectorClient` over an in-memory connection the test controls through
  `setValue(_:for:)`, `removeValue(for:)`, `replaceValues(_:)`, `holdInitialization()`,
  `completeInitialization()`, `failInitialization()`, `holdContextUpdate()`,
  `completeContextUpdate()`, `failContextUpdate()`, and `contextUpdates`. Values are `TestValue`s,
  written as literals. It opens no connection, sends no telemetry, and does not observe the app
  lifecycle. Link it into test targets only.

### Changed

- `isInitializing` now means the client is trying to get its very first config state. It becomes
  `true` when `initialize(context:)` is called on a client that has never received config state,
  stays `true` through timeouts and retries, and becomes `false` when the first config state
  arrives, when an unrecoverable connection error stops the retries, or on `close()`. Before, it
  turned `false` as soon as `initialize(context:)` returned, including after a timeout while the
  client kept retrying, and a later `initialize(context:)` on a client that already had config
  state set it again.

## [1.6.0] - 2026-09-29

### Changed

- **Breaking:** `ClientEvent.configsUpdated` now carries a `ConfigsUpdate` struct instead of a
  `[String]`. Its `keys` are the keys the update carried, as before, and its new `removedKeys` are
  the keys a full update no longer carried, so a listener can tell a config that was removed from
  one that was updated. Every `case let .configsUpdated(keys)` pattern becomes
  `case let .configsUpdated(update)` and reads `update.keys`. Later fields can be added to the
  struct without another break.

- `ConnectionOptions.pollingInterval` has a minimum of 30 seconds; the default stays 60 seconds. A
  value below the minimum is raised to 30 seconds with a single warning when a `.polling` client is
  created, and the options keep the configured value. A zero or negative interval used to be passed
  through as given, which fetched once and never polled again.

## [1.5.1] - 2026-09-26

### Fixed

- Include app name and version in the telemetry report, so they can be presented in activity graphs.

## [1.5.0] - 2026-09-25

### Changed

- A boolean, integer, or float config read as a `String` now evaluates to the default value with
  the `.typeMismatch` reason, instead of the value's text with `.foundMatch`. `ConfigValueKind.string`
  reads from string, enum, URL, custom, and JSON configs; a JSON config still reads as its raw
  document.

## [1.4.0] - 2026-09-21

### Added

- ConfigDirector's own wrappers, starting with the OpenFeature provider, can report their name and
  version to the server in place of this SDK's. This is not part of the public API: it is only
  reachable through `@_spi(ConfigDirectorWrapper) import ConfigDirector`, and applications cannot
  supply a name of their own.

## [1.3.0] - 2026-09-18

### Fixed

- HTTP 429 response codes from the SDK server are no longer treated as a fatal error. These need to be handled as transient errors so the client continues to retry and reconnects once the rate limit is cleared.

## [1.2.0] - 2026-09-02

### Fixed

- A trait holding a non-finite `Double`, such as `.nan` or `.infinity`, is sent as `null` the way
  the JavaScript SDK sends it. It used to make the request body impossible to encode, so
  `initialize(context:)` and `updateContext(_:)` never reached the server: `.streaming` logged the
  failure and kept the previous context, and `.polling` reported the new context as current while
  logging a warning on every poll.
- In `.streaming` mode, a `pauseNetwork()` or `close()` that landed while a connection attempt was
  being set up could leave that connection open and reconnecting on its own.

### Removed

- The `.oneTime` connection mode. Streaming remains the default, and `.polling` covers clients that
  should fetch on an interval rather than hold a connection open.

## [1.1.0] - 2026-09-02

### Changed

- A `baseURL` whose path has no trailing slash, such as `https://proxy.example.com/configdirector`,
  now keeps that path when the SDK builds its endpoints. It used to resolve relative to the parent,
  dropping the last path component.
- In `.polling` mode, a transient failure on the first fetch of `initialize(context:)` or
  `updateContext(_:)` no longer returns early with an error. The context is applied, polling
  continues on the interval, and the call waits for the first successful poll up to the timeout,
  the way `.streaming` mode already behaved. A `.oneTime` client, which never retries, still
  reports the failure and keeps the previous context.
- `ConsoleLogger` writes debug messages as private, since they carry config values. They are shown
  in full while a debugger is attached and redacted from the unified log otherwise. Warnings and
  errors are still public.
- Reconnection delays in `.streaming` mode are spread out with jitter, and a connection that opens
  but delivers nothing no longer resets the backoff.

### Fixed

- A `values(for:default:)` stream now falls back to its default when a full config update no
  longer carries its config. It used to keep yielding the last value it had seen.
- Passing `.infinity` as `timeout` or `pollingInterval` no longer traps.
- `updateContext(_:)` calls that overlap, or that race with the reconnection performed when the
  app returns to the foreground, now apply in the order they were made. The last one made is the
  one that wins.
- `.ready` is no longer published before the new context is in effect when config state arrives
  on the heels of the connection opening.
- In `.polling` mode, an `updateContext(_:)` after an unrecoverable error now logs that error
  again instead of claiming the client will keep retrying, and the network is left alone when
  `pauseNetwork()` or `close()` is called while a connection attempt is in flight.
- The `Last-Event-ID` header is omitted after the server resets the event id to empty, as the
  server-sent events specification requires.
- A rejected response's body is cut to 200 characters in the error message.
- Telemetry no longer attributes an evaluation to the context it was not made against. Reading a
  config immediately after `updateContext(_:)` returned could be reported in the batch belonging to
  the previous context, because the collector was told about the new context in a detached task
  that had not necessarily run yet.

## [1.0.0] - 2026-08-30

### Added

- `ConfigDirectorClient`, evaluating configs against a `ConfigDirectorContext` of `id`, `name`,
  `traits` and `isAnonymous`. `updateContext(_:)` re-evaluates every config against a new identity,
  keeping the previous one in effect until the reconnection succeeds or times out.
- Synchronous `value(for:default:)`, safe to call from a SwiftUI `body`. `Bool`, `String`, `Int` and
  `Double` are supported, and any type can be read from a config by conforming to `ConfigValue`.
- `value(for:as:default:)`, decoding a JSON config into any `Decodable` type.
- `values(for:default:)`, an `AsyncStream` that yields the current value on subscription and then
  each change, without re-emitting a value that did not change.
- Three connection modes: `.streaming` over server-sent events, `.polling` on an interval, and
  `.oneTime`. Streaming reconnects on its own with a backoff, and stops on an unrecoverable status.
- Telemetry that aggregates config evaluations and reports them off the caller's thread, so
  evaluating a config never waits on the network.
- `pausesWhileBackgrounded`, dropping the connection while the app is backgrounded and restoring it
  on return, plus `pauseNetwork()` and `resumeNetwork()` to drive that manually.
- `events` and `evaluations` streams, publishing client lifecycle changes and every individual
  config evaluation.
- `ConfigDirectorLogger`, with a `ConsoleLogger` writing to the unified logging system under the
  `com.configdirector.sdk` subsystem.
- Support for iOS 15, iPadOS 15, macOS 12, tvOS 15 and watchOS 8, built in Swift 6 language mode
  under strict concurrency, with every public type `Sendable`.
