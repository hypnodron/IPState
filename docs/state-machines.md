# State machines

IP State uses local enums to describe workflow states. State payloads own their request identities and active tasks.
The existing observable properties remain projections of these states, so the menu and settings retain their behavior.

## App lifetime

`AppModel.LifecycleState` owns the process lifecycle:

```mermaid
stateDiagram-v2
    [*] --> notStarted
    notStarted --> awake: start
    awake --> sleeping: sleep
    sleeping --> sleeping: sleep
    sleeping --> awake: wake
    awake --> awake: wake
    notStarted --> stopped: stop
    awake --> stopped: stop
    sleeping --> stopped: stop
    stopped --> [*]
```

- Start is accepted once. Shutdown is terminal.
- Manual refresh can run before platform monitoring starts.
- Sleep and shutdown block new refreshes, timers, and recovery checks.
- Sleep and wake reset the connection-alert baseline.
- Platform events received during sleep can update the path, but cannot start lookups.

`SystemAppLifecycleMonitor.State` owns native resources: `notStarted → monitoring → stopped`.
Only `monitoring` owns a path monitor and workspace observers. Queued callbacks check this state before delivery.
Repeated start calls cannot register duplicate observers. Stop also rejects callbacks already queued on the main actor.

## Address and location checks

`AppModel.RefreshSchedule` tracks each address family separately. A family is idle, waiting for a timer, or checking.
Manual refresh replaces the current work. Cancelled work skips requests that have yet to start.
An interval change reschedules waiting timers. An active check uses the latest interval when it finishes.
Timer and check completions must match the active request before they can schedule new work.

`IPMonitor.AddressState` separates activity from result freshness:

| State | Meaning | Accepted transitions |
| --- | --- | --- |
| `idle(freshness)` | No address request is active | Refresh or offline |
| `refreshing(id, freshness)` | One request owns address completion | Success, failure, replacement, cancellation, or offline |
| `offline` | No network path; the retained result is stale | Reconnect to idle |

Success makes the retained result current. Failure preserves its data and marks it stale.
Cancellation returns to idle without inventing a new result. Only the matching request can finish a refresh.
Callbacks can cancel a refresh synchronously; its identity is checked again before further state changes.

`IPMonitor.LocationState` tracks idle, a detected change awaiting enrichment, or an active lookup.
The active lookup owns its address, task, and any change it must complete.
Unchanged-address polls share the lookup. Cancelling one waiter leaves it active.
A changed IP or explicit monitor cancellation ends the lookup. The monitor completes any pending alert with the cache result for its own IP.

`IPLocationCache.Lookup` classifies a cache read as `fresh(location)`, `stale(location)`, or `missing`.
Entries become stale after 24 hours and expire after seven days. Expiry removes them; stale entries remain visible during revalidation.

## Connectivity and recovery

`NetworkCondition` remains the user-facing state: checking, online, offline, unreachable, or lookup unavailable.
Private states describe the evidence and work behind it:

| Owner | States | Transition rule |
| --- | --- | --- |
| `NetworkHealth.PathState` | Unknown, available, unavailable | An unavailable path blocks probes and successful lookup callbacks |
| `NetworkHealth.ProbeState` | Idle, running, cooldown | Concurrent callers share a probe; matching completion starts cooldown |
| `NetworkHealth.ConnectionBaseline` | Unknown, reachable, unreachable | The first confirmed state is silent; later changes produce one alert |
| `AppModel.RecoveryState` | Idle, waiting, checking | An unreachable connection schedules a three-second wait, then a recovery probe |

Normal probes have a 30-second cooldown window on a monotonic clock, measured from request start.
A probe may run when the clock is outside that window. Recovery checks bypass the window while the Internet remains unreachable.
A successful address snapshot confirms a path only if its request began after the path was observed.
The request and path use a monotonic clock for this comparison. The displayed update time still uses wall time.
A path change, successful lookup, sleep, or shutdown invalidates pending probes. Cancelling one waiter leaves a shared probe useful.
Each recovery continuation checks its phase and identity. A failed timer releases its waiting state.
If a normal probe restores connectivity during the recovery wait, the app cancels the timer and checks both addresses.
If a recovery check already shares the probe, its continuation starts the address checks.

## Notifications and updates

`AlertQueue.State` is idle or delivering. Its delivering state owns the current queue tail and its identity.
New deliveries wait for that tail. Cancellation propagates through queued predecessors, then returns the queue to idle.
An older completion cannot clear a replacement queue. IP alerts and connection alerts use separate queues.

`NotificationService.TestState` moves from idle to sending, then to sent, permission required, or failed.
Cancellation returns an unfinished test to idle. Duplicate tests are ignored during sending; completed and failed tests allow retries.
The button state and result message derive from this one value.

`AppUpdater.StartupState` is not started, started, or failed. A failed start can retry; a successful start cannot repeat.
Sparkle owns the remaining update workflow.

macOS owns permission status. `NotificationService.AuthorizationRequest` tracks whether a system request is in progress.
Concurrent callers share that request through the status refresh that follows it.
Permission reads carry a revision, so a delayed response cannot replace a newer status.

`AppModel.AutomaticAuthorization` moves from idle to checking when app alerts need permission.
Shutdown or disabling the last alert type cancels the app's pending check before it can start a prompt.
The notification service owns a system request once it starts. A manual test can still request permission.

`AppModel.LoginState` stores the last observed login item status or a failed registration attempt with its status.
The toggle and approval hint follow that status. A system status change replaces any previous attempt error.

## Settings edits and history

`NumberSettingField.EditState` is synced or edited. The synced field displays the current bound value.
An edited field holds a draft until Return, focus loss, or removal. Commit accepts a valid number and returns to synced.
An untouched field never writes its displayed text back to the setting.

`IPHistory.State` is disabled, recording, unreadable, or save failed. A failed save still keeps entries in memory.
Clearing history removes saved entries. Opting out also stops recording and clears entries.
Startup with history off finishes any interrupted opt-out by removing leftover saved entries.
Startup with history on applies the saved limit to disk if an interrupted trim left extra entries.

## Remaining state

The scan also covered preferences, menu formatting, settings windows, provider fallbacks, and release scripts.
Independent preferences, saved records, and parser accumulators remain ordinary data.
SwiftUI owns field focus. AppKit frame-restoration and reentrancy flags remain local guards.
Provider fallbacks are sequential request loops; release scripts and Actions already express their steps directly.
