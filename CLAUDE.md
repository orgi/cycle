# Instructions to CLAUDE

## Application Overview

This repository contains an application for mobile phones (Android + IOS).
The app ca be used by cyclists as a replacement for an actual bike computer.
Target use case:

* Running on a mobile phone
* Mobile phone mounted on the bike
* Screen is always on (using black background & dark mode where possible for max battery saving with OLED)
* Screen will/can display different metrics like
  * Current speed
  * Average speed
  * Trip distance
  * Sensor-based
    * Heart Rate (BLE)
    * Cadence (BLE)
    * Speed (BLE) - combined with GPS speed for max accurracy
  * Map with current location (openstreetmaps offline maps, vector-based maps)
* Additional features
  * Follow track (loaded GPX)
  * Upload track to Strava and other online services (official APIs only — see M6)
  * Upload track to self-hosted server
* Usage features
  * Possible to start/stop track using physical buttons (where possible)
  * Local database for storing all tracks

## Versioning

For all builds that will be installed on the device, make sure to strictly follow semantic versioning. Also, every build MUST ALWAYS increase the build number.
Also, a changelog has to be maintained.

**The build number alone is NEVER enough when the change adds a feature or fixes a bug.** Every
installed build is a release: bump MINOR for new features (reset PATCH), PATCH for fixes only —
see the detailed rules in the second "Versioning" section at the end of this file.

## Testing

Every feature, bugfix other other changes to the source code ALWAYS needs to be tested.

* For the general code testing there ALWAYS have to be unit tests.
* For the system testing there needs to be at last a GUI test
* Tests need to be executed for acceptance of any automated edit
* Build for Android 32 & 64 bit shall ALWWAYS be done to verify a change.

The actual phones available for manual testing will be

* A Galaxy A33 5G (64 bit)
* Possibly a Galaxy A3 2017 (32 bit)

If either (or both) phones are connected while you are implementing a new feature / bugfix or any other changes, ALWAYS install the latest app w/o uninstalling the previous one to keep the database intact.

When installing the app using adb, NEVER uninstall the existing app to avoid data loss.

## Tech stack & architecture

* **Framework:** Flutter (Dart), single codebase for Android + iOS.
* **Material comes from `package:material_ui`** (since 0.17.2, Flutter 3.50): import
  `package:material_ui/material_ui.dart`, **never `package:flutter/material.dart`** (deprecated
  in 3.50; `package:flutter/cupertino.dart` too — use `widgets.dart` when only widgets are
  needed). Material types from the two libraries are *different types*, so widgets that need a
  Material ancestor/theme must come from the same library as the app's `MaterialApp`: go_router
  ≥ 18 (it picks `MaterialPage` transitions by finding *our* `MaterialApp`; 17 found none and
  would have dropped the transitions and iOS swipe-back) and flutter_riverpod ≥ 3.5 use
  `material_ui`; the vendored mapsforge_flutter is patched to it (PATCH.md patch 6, its zoom
  buttons); fl_chart still uses the old library but only reads `Theme.of` (falls back to
  defaults — fine with our charts' touch/titles off). A new dependency that renders Material
  widgets must support `material_ui`.
* **State management:** Riverpod 3 (`flutter_riverpod`) — use the modern `Notifier`
  API, not the deprecated `StateNotifier`.
* **Routing:** `go_router`.
* **Maps:** Mapsforge via `mapsforge_flutter` (pure-Dart, works Android+iOS), rendering
  offline **vector** `.map` files. Maps are **not bundled in the build**; users download
  ready-made per-region packs (Alps/Europe/by country) on demand from **OpenAndroMaps**
  (free, no account) — OruxMaps-style. A small `monaco.map` ships as a demo so the map
  works out of the box. Render themes: our own minimal Dark/Light/B&W (`assets/render_themes/
  {dark,light,bw}.xml`, no symbol assets) are the default; the optional **Detailed** and
  **Detailed — Dark** styles are mapsforge_flutter's own LGPL-3.0 themes (`detailed.xml` =
  upstream `mapsforge_default.xml`, `detailed_dark.xml` = upstream `darkrender.xml`, both
  unmodified apart from a provenance header). Their symbols/patterns are `src="jar:…"`, which
  mapsforge's default loader resolves to `packages/mapsforge_flutter_rendertheme/assets/`; that
  package doesn't declare them, so `pubspec.yaml` lists exactly the files used and
  `test/unit/detailed_theme_assets_test.dart` loads each one from the bundle (a missing
  symbol doesn't fail the build, it just doesn't render). **Don't bundle OpenAndroMaps'
  Elevate/Elements themes** (they replaced them): their licence (CC BY-NC-SA; commercial use
  only as the complete unmodified theme, OpenAndroMaps asks for written permission) rules out
  a store release; `biker.xml` in the upstream example app is Elevate-derived too. A stored
  `elements`/`elementsDark` choice is read as `detailed`/`detailedDark`
  (`_colorSchemeFromName`). [M2]
  * **Vendored + patched** at `third_party/mapsforge_flutter` (via `dependency_overrides`,
    see `third_party/mapsforge_flutter/PATCH.md`): upstream 4.0.0's `TileJobQueue` emitted
    tilesets stamped with the render's *old* center and dropped position updates while a
    render was in flight, so a GPS-follow map left the tiles frozen and jumped ~one tile
    (~hundreds of m) at a time while the marker/track followed correctly. The patch
    re-stamps every emitted tileset to `mapModel.lastPosition` (cheap re-projection of
    already-loaded tiles) so the map pans smoothly. Drop the override if fixed upstream.
    Later patches (all in `PATCH.md`): no map rotation, scale-aware tile coverage, one bad
    marker can't abort a batch, an interrupted pinch, `material_ui` imports, and (0.29.1)
    **no "No data available" tiles** — a tile outside the installed map's data is an empty
    picture, not mapsforge's grey frame with red text, and is *emitted*: upstream only
    emitted after a tile with data, so a view wholly outside the map kept the previous
    place's tile set, drawn around the dot (`test/unit/map_outside_tiles_test.dart`). The
    vendored files have **CRLF** line endings — keep them (an edit through Python's text
    mode turned a 19-line patch into a 563-line diff). The map GUI test logs ~300
    pre-existing "Image is already disposed" tile-paint errors (caught in `TilePainter`,
    same before patch 7) while following a GPX route.
* **GPS: native continuous `LocationManager` on Android (NOT geolocator).** Android uses
  ONE held-open `LocationManager.requestLocationUpdates(GPS_PROVIDER, 1000ms, 0f)` in
  `MainActivity.kt`, streamed to Dart over the `cycle/location` EventChannel and consumed by
  `NativeLocationService` (`lib/core/services/native_location_service.dart`,
  `locationServiceProvider` picks it on Android). This is exactly what OruxMaps does, and —
  proven on the real A33 via `dumpsys location` — the only thing that holds a solid fix here.
  **iOS uses `AppleLocationService`** (`lib/core/services/apple_location_service.dart`): ONE
  continuous Core Location request via geolocator's `getPositionStream` (`AppleSettings`:
  `fitness`, `pauseLocationUpdatesAutomatically: false`, background updates on with
  `UIBackgroundModes: location`). The "don't use `getPositionStream`" rule below is about
  geolocator's *Android* implementation on the A33; on iOS the stream is Core Location's own
  continuous updates, the standard way to track. It also implements `LocationPowerControl`,
  so the GPS lifecycle gate below runs **in Dart** on iOS (`AppLifecycleListener` +
  recording state; `locationPowerControlProvider` returns the same instance). The
  `flutter_foreground_task` service is Android-only (`NoopRecordingForegroundService` on iOS).
  Other platforms fall back to `GeolocatorLocationService` (`location_service.dart`).
  Permission still goes through geolocator (that part is fine); only the position stream is
  native.
  * **Why native, not geolocator (both of its paths failed on the A33).** (1) One-shot
    `getCurrentPosition` polling **cold-restarts the GPS on every call** — `dumpsys`/logcat
    showed `mStarted=false → startNavigating` per poll and the request toggling ON/OFF every
    1-2s, so the receiver never settled into a lock; back-to-back polling made it *worse*
    (no fix at all). (2) `getPositionStream` **never engages the receiver** on this hardware
    (no fixes, no GPS icon). A raw `LocationManager` request registered natively holds ONE
    continuous request (dumpsys: a single `@+1s0ms HIGH_ACCURACY` that stays on for minutes,
    like OruxMaps) so the GPS keeps navigating. **Do NOT go back to geolocator for the
    position stream**, and do NOT reintroduce `getPositionStream` or `getCurrentPosition`
    polling.
  * **Verify on the real A33, via dumpsys — not the emulator, not a location dot.** The
    emulator's `geo fix` satisfies `getLastKnownLocation`, so a dot on the map (or a stale
    `last location` in dumpsys) does NOT prove live fixes are flowing. Confirm
    `dumpsys location` shows Cycle's `gps provider` request held **continuously** (not
    toggling OFF between fixes) like OruxMaps'.
  * **GPS starts at app launch, ahead of the UI.** `main()` owns the `ProviderContainer`
    and warms `currentPositionProvider` (+ `ensurePermission`) immediately, before
    `runApp`, so acquisition begins the instant the app starts rather than when the map
    screen finishes building (behind the async map load). GPS is the priority sensor.
  * **The GPS request is held only while it has a consumer** (`MainActivity.updateLocationUpdates`):
    Dart is listening AND (the app is in the foreground OR a ride is recording). It used to
    stay registered for the whole process lifetime — `removeUpdates` ran only in `onDestroy`,
    and `onCancel` never fires because Dart never cancels the stream — so the receiver kept
    navigating at 1 Hz after a ride was stopped, in the background, screen off, until Android
    reclaimed the process. That drain is invisible to the per-ride battery stat (sampled only
    between Start and Stop), which is what made Android's per-app battery usage read several
    percent higher than the recorded rides accounted for. Recording state is pushed across the
    `cycle/location_control` MethodChannel (`lib/core/services/location_power_control.dart`,
    from `RecordingController.start`/`resume`/`stop`); the foreground half the activity knows
    from `onResume`/`onPause`. **This is a lifecycle gate, not a duty cycle** — while the
    request is registered it is still the ONE continuous 1 Hz request, started/stopped only on
    a foreground/background or recording transition, never per fix. Do NOT "save more" by
    raising the interval when idle: a longer interval lets the receiver duty-cycle, which is
    the same "never settles into a lock" failure documented above, for little real saving.
    **`setRecordingActive(true)` must be the FIRST thing `start()`/`resume()` do**, before the
    wakelock/DB write/foreground-service start — starting the foreground service can push the
    activity through `onPause` (it may raise a notification-permission dialog), and a pause
    evaluated while the gate still reads "not recording" drops the GPS request one second into
    the ride. Caught on the emulator via `dumpsys location` (a `-registration` right after the
    volume-key start, with no re-registration); the four-state probe — foreground idle /
    background idle / foreground recording / background recording — is what makes this visible,
    so re-run it after touching either side of the gate.
  * **Heights are above sea level on both platforms** (0.9.0). Android's
    `Location.altitude` is above the WGS84 ellipsoid (~48 m more in Bavaria); iOS's is
    above sea level. `MainActivity` adds an NMEA listener to the **same** running request
    (no request of its own; registered/removed with it) and sends the latest GGA sentence
    with every fix, plus Android 14's own `mslAltitudeMeters` when present;
    `SeaLevelAltitude` (`lib/core/services/sea_level_altitude.dart`, unit-tested) matches
    the GGA to the fix's second and keeps the last ellipsoid–sea-level offset for a fix
    without one, so the height never jumps by the offset (the climb would count it). The
    emulator ignores injected NMEA (`geo nmea`), so this path is only proven on a real
    phone: check ELEV against a known height, and `dumpsys location` still shows the one
    continuous request. Rides recorded before keep their ellipsoid heights.
  * **Bad-fix rejection is accuracy-based, not speed-based.** A fix whose GPS-chip
    accuracy estimate is worse than 10 m is kept out of the **ride** — distance/time/max,
    saved points (`RideController`), the drawn track line and auto-start
    (`lib/core/utils/gps_accuracy_filter.dart`, `isAccurateEnough`; a fix with no
    reported accuracy is kept). **Not at the source** (since 0.5.3): the location services
    pass every fix on, so the location dot and the speed display follow it. Dropping them
    at the source froze the dot while standing still — on the A33 nearly every gap in the
    recorded fixes is at 0 km/h (3-79 s), so after a wrong turn the dot sat where the
    rider had been, not where they'd stopped. An earlier approach rejected fixes by *implied speed*
    (`GpsOutlierFilter`, live in `location_service.dart` + a flat 200 m per-leg cap in
    `RideMetricsAccumulator`) — field data on the Galaxy A3 2017 showed this didn't
    work: a slow sustained drift (e.g. multipath under tree cover) never looks "too
    fast" so it sailed through un-flagged and showed up as the track wandering off
    the real road for a stretch (the "clean spikes" tool couldn't fix it either, since
    none of those points individually look like a spike to that same algorithm) —
    while a *genuine* fast/sparse-fix descent after a real GPS gap of tens of seconds
    produced a large-but-plausible-speed leg that got its **entire distance silently
    discarded** by the flat 200 m cap, undercounting real rides. `GpsOutlierFilter`
    and the 200 m cap were reverted from the live path; `GpsOutlierFilter` itself is
    kept only as the manual "clean spikes" repair tool on the ride-detail screen and
    for crash-interrupted-track recovery (`track_repair.dart`) — deliberately a
    legacy/manual path, since GPS accuracy isn't persisted per point (no schema
    change), so old tracks can't be re-judged by accuracy after the fact.
  * **Distance is accumulated via streaming path simplification, not raw position
    summing and not speed integration (jitter, not spikes).** Even with every fix
    passing the accuracy filter above, summing the haversine leg between *every*
    consecutive 1 Hz fix reads several percent long vs. a reference track (Komoot)
    with no spikes/outliers involved — plain GPS jitter around the true position
    adds spurious zig-zag length (the "coastline paradox"), and it does so
    *continuously while riding*, not just when stationary: a first attempt at a fix
    gated out only small (near-stationary) legs, which turned out to do nothing in
    practice, since real per-sample movement at riding speed already clears any sane
    minimum-leg-length gate on its own. A **second** attempt integrated the GPS
    chip's own Doppler-measured speed (`GeoSample.speedMps`) over elapsed time
    instead of differencing positions — this avoided the jitter bias but traded it
    for a larger one in the other direction: field data from two real rides against
    known (Komoot-planned) route distances showed it **undercounting by 4-6%**, and
    every geometric alternative tried at the time (raw sum, fixed-time-window
    displacement, batch Douglas-Peucker) came out *higher*, not lower, ruling out
    "just needs more smoothing" — the reported speed itself isn't a reliable basis
    for distance. `RideMetricsAccumulator` (`lib/core/metrics/ride_metrics_accumulator.dart`)
    now instead runs an **incremental, buffered Douglas-Peucker-style streaming
    simplifier**: every point since the last committed anchor is buffered, and on
    each new point *all* buffered points are re-tested against the line from the
    anchor to the new point; if all stay within `_simplifyEpsilonMeters` (5 m,
    swept 3-10 m against the same two real rides — independently re-planned in
    Komoot to 27.20 km / 40.80 km, ~1000-1600 points each — landing within
    -0.74%/+0.64%) they're absorbed as
    noise on one straight bit of path with no added zig-zag length, otherwise the
    line up to the last still-valid point is committed as real distance and a new
    run starts there. Testing every buffered point against the anchor→newest line
    (not just the immediately-preceding point) matters: a naive two-point "sleeve"
    that only compares against the prior candidate lets one noisy point corrupt the
    reference line for the next comparison ("noise chasing noise") — verified to
    overcount by 60%+ against synthetic alternating jitter of just 1.5-2m: the
    buffered/re-tested version resolves cleanly up to ~3.5m of the same synthetic
    jitter. This is the streaming (single-pass, small bounded state) form of what a
    batch Douglas-Peucker would produce, so it can drive the live distance display
    incrementally — the batch algorithm needs the whole path to recursively find the
    worst-deviating point, which live recording doesn't have yet. Applies to both
    live recording and `track_repair.dart`'s replay (same accumulator) — existing
    rides recorded under either earlier approach can be corrected via Settings →
    Data → "Recalculate ride distances".
    **Turning back** (0.10.1): the "within 5 m" test measures to the *infinite* line,
    so a ride back along the same road (a dead end, an out-and-back) never broke the
    run and counted as the straight distance from the anchor to the newest fix
    (1.5 km out and back read 450 m). A buffered point more than `_turnBackMeters`
    (30 m) beyond either end of the anchor→newest line is a turn-back: the run is
    committed **up to that point** (not to the last still-valid one) and the points
    since start the next run. **Not 5 m** (plain distance to the segment): on the
    A33's June/July 2026 rides, along-road GPS noise then counted as tiny turn-backs
    (+3-4%; rides 44/45 of the A33 backup, most likely the two Komoot reference rides,
    moved to +1.6%/+3.7%). At 30 m, replaying every ride of a full A33 backup
    (`~/cycle-backups/a33_20261014_post_upgrade.sqlite`, ~830 rides, old vs new
    accumulator over the saved points) changed only rides with real turn-backs:
    total +0.03 %, max +1.75 km, none shorter. Re-run such a replay after touching
    the simplifier — synthetic tests can't show what noise real rides carry.
* **BLE sensors:** `universal_ble` (BSD-3, Navideck; pinned to 2.x) using the standard
  Bluetooth SIG GATT profiles (HR `0x180D`, CSC `0x1816`, Power `0x1818`); modern Garmin
  dual-band sensors work over BLE with no special code. Parsers + CSC speed/cadence + GPS/BLE
  speed fusion live in `lib/core/sensors/` (pure Dart, heavily unit-tested); the universal_ble
  glue is in `ble_sensor_service.dart` behind a `SensorService` interface (fake for
  tests/emulator). Its connection logic is unit-tested against a fake universal_ble platform
  (`UniversalBle.setInstance`, `test/unit/ble_sensor_service_test.dart`) that models native GATT
  clients the way universal_ble's Android code does — only the newest client per device is
  remembered, so a second connect while one is pending leaks the older one.
  **Replaced flutter_blue_plus** (2026-10): FBP 2.x switched to a custom licence (free only for
  personal/non-profit use, relicensing forbidden), incompatible with GPL-3.0 and with ever
  earning money from the app. **Don't go back to FBP 2.x.** The on-device findings below were
  made with FBP; the strategy carried over unchanged, but re-verify them on the A33/iPhone after
  touching this code. Two universal_ble specifics: (1) a connect's `timeout` only bounds the
  *Dart* wait — the native request keeps going — so a timed-out direct attempt is cancelled with
  `UniversalBle.disconnect` before registering autoConnect, and a pending autoConnect is
  cancelled before the next direct attempt (otherwise every 30 s retry tick would add a GATT
  client); (2) names only come with scan results, so they're cached from scans and, for a
  sensor linked without a scan, looked up via `getSystemDevices` (with our service filter on
  iOS, where it's required; *without* one on Android, where a filter makes universal_ble connect
  to every system device); (3) it doesn't merge duplicate connects the way FBP did, so
  `_directInFlight` allows one direct attempt per sensor at a time — `resumeConnections()`
  connects and then runs a retry tick at once, which opened two GATT clients to the same HR
  strap on the A33 (two `clientConnect … isDirect=true` 50 ms apart in `dumpsys
  bluetooth_manager`); (4) "was this a real link?" (re-register autoConnect after a drop, but
  not after a failed attempt) is `_linkUp`, set on the radio-level connection event — not
  `_connected[id].connected`, which only flips after service discovery: on the A33 a link
  left over from a killed app process connected in 80 ms and was torn down mid-discovery,
  leaving nothing pending; (5) `suspendConnections`/`resumeConnections` are serialized
  (`_transition`): `SensorPowerGate` fires them unawaited, and on iOS (no grace, the app frozen
  at the lock) both run on unlock — the suspension's teardown then cancelled the connect the
  resume had just started and dropped the target (seen in `idevicesyslog`: two
  `CBMsgIdConnectPeripheral` then two `CBMsgIdCancelPeripheralConnection`, then silence);
  (6) on iOS a CoreBluetooth connect never times out, so retry ticks leave a pending
  autoConnect alone (`_pendingConnectWaits`) instead of cancelling and re-issuing it every
  12-18 s. Bluetooth runtime permissions are requested in `ensureReady()` (FBP did that
  implicitly). On iOS, Bluetooth and GPS start in parallel at launch (both at the same second
  in the log); a sensor that links late was out of reach, not waiting for the GPS.
  **Reconnection: one-shot DIRECT connect, no app-level BLE scanning.**
  `BleSensorService.connect()`/`setActiveTargets()` do a one-shot
  `UniversalBle.connect(autoConnect: false)` per target (`_attemptDirectConnect`) — a direct
  connect links fast when the sensor is advertising (a worn HR strap, a spinning cadence
  sensor), whereas passive `autoConnect: true` frequently **never links a present sensor**
  (confirmed on-device: the app registered autoConnect for a worn HR sensor and it stayed
  disconnected — the library made the connect call, no link; switching to a direct connect linked it
  in ~2s). Crucially a direct connect does NOT scan, so — unlike the removed active-scan
  loop — it doesn't disturb the GPS radio. If the sensor isn't reachable now, it falls back
  to passive `autoConnect: true` (quiet on the radio) for later; a **mid-ride drop** of an
  active target also re-registers passive autoConnect (a direct retry could fight a brief
  out-of-range blip). The manual reconnect tap uses the same direct-connect path.
  **Do NOT reintroduce an app-driven active-scan retry loop.** An earlier version
  did exactly that (a periodic `startScan` — targeted `withRemoteIds`, then service-filtered
  — backing off 10s→60s while a paired sensor was missing) to make reconnection fast/
  deterministic. It **wrecked the GPS fix**: on the Galaxy A33's shared Wi-Fi/BT/GPS radio,
  an 8s BLE scan every 60s (which ran the whole ride whenever a profile listed a sensor the
  rider wasn't carrying) competed with the GNSS receiver — confirmed on-device via
  `dumpsys location` (Cycle's GPS request cold-restarting) and `logcat` (`BluetoothLeScanner
  Start/Stop Scan` every minute) next to OruxMaps holding a rock-solid continuous fix with
  zero scanning. GPS is the priority sensor; passive autoConnect is quiet on the radio. The
  trade-off — autoConnect can be slow/non-deterministic to re-link a sensor that went idle —
  is accepted; revisit sensor-reconnect speed only with an approach that does not actively
  scan during a ride. Pairing persists each sensor's `SensorKind`s alongside its id
  (`PairedSensorsStore`, migrated from the old id-only list) so callers — e.g. which
  dashboard tiles to show — know what a paired sensor *is* without needing a live connection.
  A bike profile can restrict which paired sensors it actively pursues
  (`BikeProfile.sensorIds`, `null` = all paired — see bike profiles below); `SensorService`
  exposes this as `setActiveTargets(ids)`, and `SensorConnectionController` recomputes/applies
  it whenever the active bike or its sensor selection changes.
  **Manual quick reconnect:** tapping a sensor stat tile on the home screen kicks a one-shot
  direct connect (same `_attemptDirectConnect` path) for that stat's sensor — HR/power via
  `reconnectKind(kind)`, and **SPEED vs CAD via `reconnectCsc(wantSpeed:)`**. A speed sensor
  and a cadence sensor are the *same* GATT type (CSC), so they can't be told apart by kind;
  `reconnectCsc` distinguishes them **by name** (SPD/SPEED vs CAD/RPM/CADENCE) when more than
  one CSC sensor is paired (a single one is unambiguous; unclear names → reconnect all CSC).
  Without this, both the SPEED and CAD taps reconnected *both* CSC sensors, which read as the
  two being "mixed up".
  **Bounded retry window (no scan):** `SensorService.retryConnections()` (re)arms a ~5-minute
  timer that re-issues a direct connect to any not-yet-linked target every 30s, stopping
  early once all are connected. It's armed on startup and again on **ride start/resume**
  (`RecordingController.start`/`resume`), so a sensor that wasn't ready at launch (just
  mounted / waking on the bike) still links without a tap. Direct connect only — NEVER a
  scan — so it stays clear of the GPS radio; it's bounded, not the removed perpetual loop.
  **Links are released while the app is backgrounded with no ride**
  (`SensorService.suspendConnections`/`resumeConnections`, driven by `SensorPowerGate` in
  `lib/features/sensors/application/sensor_power_gate.dart`, owned from `main()`) — the
  Bluetooth counterpart of the GPS lifecycle gate. A pending `autoConnect` registration never
  expires, so a paired sensor the rider isn't carrying keeps the BT controller reaching for it
  as long as the process lives: measured on the real A33 after a weekend of app-open standby as
  **~169 mAh (~3% of the battery) blamed on Cycle, nearly all of it screen-off**, with six GATT
  client registrations held open and — importantly — *zero* BLE scan time, so this is the cost
  of passive autoConnect itself, not of scanning. The gate condition is background AND not
  recording (a backgrounded recording ride keeps everything), with a 3s grace period (short on purpose: Android's cached-app freezer can freeze a
  backgrounded process within seconds, and a timer that loses that race never fires) so a
  quick app-switch doesn't churn registrations. **iOS gets no grace at all**
  (`SensorPowerGate.platformGrace()`): iOS suspends a backgrounded app within ~2 s, so the 3 s
  timer never fired there — verified on the iPhone 12 mini via `idevicesyslog`: locked
  22:58:41, suspended 22:58:43, and the `CBMsgIdCancelPeripheralConnection` only went out
  when iOS next woke the app (~3 min later; pending connects meanwhile stayed in
  `bluetoothd`). The same log showed `locationd` `stopLocation` 1 s after the lock, i.e. the
  Dart GPS gate (`AppleLocationService`) works. Re-check both with `idevicesyslog | grep
  cycleapp` (look for `stopLocation` and `CancelPeripheralConnection` right at the lock). `BleSensorService` keeps the desired target set
  separately from the live one, so a bike-profile switch while suspended updates the plan
  without waking the radio; resuming goes through the ordinary direct-connect path plus the
  bounded retry window, adding no scan. Verify with
  `adb shell dumpsys bluetooth_manager | grep -c "app: com.cycleapp.cycle"` — the GATT client
  count should fall to zero shortly after backgrounding without a ride, and come back on resume.
  With flutter_blue_plus there was a **~1-minute tail** before it reached zero (FBP queued
  connect calls and couldn't abort one in flight; verified on a real A33: `SUSPEND` at 00:51:35,
  last client unregistered 00:52:31). universal_ble doesn't queue connects and its `disconnect`
  aborts an in-flight one, which `_removeTarget` now does, so the count **should drop to zero
  within seconds** — not yet verified on the A33. Still sample repeatedly over ~90 s rather than
  trusting one reading.
  **Sensor values live only as long as their sensor's link** (`SensorSnapshotMerger`,
  `lib/core/sensors/sensor_snapshot_merger.dart`, pure + unit-tested; used by both
  `BleSensorService` and the test fake). Each linked device keeps its own partial snapshot; the
  merged one is recomputed from the devices present, and a disconnect/removal drops that
  device's contribution and **re-emits**. It used to be one global snapshot built with
  `copyWith(x ?? this.x)` — which can never set a field back to null — and nothing cleared or
  re-emitted on disconnect, so (a) a removed HR strap's last bpm stayed on the dashboard and was
  stamped onto every point of the *next* ride (`RideController._latestSnapshot` →
  `recordPoint`), corrupting its average; same for cadence and power; and (b) a cadence-only
  CSC sensor's results always carry `speed = null` ("hold"), so with one global snapshot every
  cadence notification re-broadcast a departed speed sensor's last wheel speed, which
  `RideController._onSnapshot` fed to `SpeedFusion.updateBle` stamped *now* — a fresh BLE
  reading — keeping the speed tile "from sensor" green. (RideController's "speed sensor
  dropped → clearBle" check can't help: speed and cadence sensors are the same
  `SensorKind.speedCadence`.) The CSC hold is preserved — *within* a live link a null field
  keeps that device's last value — but it ends with the link. `stale_sensor_values_test.dart`
  reproduces all three field symptoms end-to-end; mutation-checked (making `remove` a no-op
  fails exactly those three, with the linked-sensor control still passing).
* **Local DB:** `drift` (SQLite) for tracks/trackpoints. [M4]
  **Deleting a ride is a soft delete** (schema v5): `AppDatabase.deleteTrack` sets
  `deletedAt` (the "Recently deleted" trash, `RecentlyDeletedScreen`); `allTracks`/
  `watchTracks`/`tracksMatching` hide trashed rows, `allTracksIncludingDeleted` doesn't (use it
  for import dedup, so an old backup can't resurrect a deleted ride). `restoreTrack` undoes it;
  `purgeTrack` drops the points and keeps the row as a `pointsPurged` deletion marker for sync
  (or erases it outright for a duplicate whose start time is still live, or an unfinished crash
  artefact). `purgeExpiredTrash` runs at launch with `AppSettings.retentionDays` (default 30).
  **Never migrate the only copy:** `AppDatabase._open` calls `backupBeforeMigration`
  (`lib/core/db/migration_backup.dart`), which `VACUUM INTO`s `backups/cycle_backup_pre_v<N>_…`
  through a raw sqlite3 connection before drift opens/migrates an older-schema DB — bump
  `AppDatabase.kSchemaVersion` and this happens automatically for every future migration.
  **Migrations must be idempotent** (`_addColumnIfMissing` / `_createTableIfMissing`, never a
  bare `m.addColumn`): drift runs `onUpgrade` on *any* version mismatch — including an older
  build opening a newer DB — and then stamps its own `schemaVersion`. So installing a `main`
  build (v4) over a sync build (v5) reset `user_version` to 4 while the v5 columns stayed, and
  the next v5 build's plain `ADD COLUMN` died with "duplicate column name: name_clock" — the
  app couldn't open its DB at all (real iPhone, 2038 → main → 2045). Builds from different
  branches get installed on the same phones, so assume any up/down order.
* **Ride sync (WebDAV / Nextcloud):** `lib/core/sync/` (pure Dart, no plugin) + `features/sync/`.
  Settings → Data → Sync. Syncs through a `Cycle/` folder on the user's own WebDAV server
  (Nextcloud first-class: Login Flow v2 in `nextcloud_login_flow.dart` gets an app password via
  the browser; any WebDAV works with user + app password).
  * **Data model:** a ride's identity is its `startedAt` in whole seconds (same key every import
    dedups on). It syncs as four separately-versioned parts — name, bike, geometry (points +
    stats), deleted — each with a `SyncClock` (`<15-digit epoch ms>@<deviceId>`, string-ordered;
    `null` = pre-sync, oldest). Every `AppDatabase` edit method stamps its part's clock
    (`renameTrack`→name, `setTrackBikeProfile`/`assign*`→bike, `finalizeTrack`/
    `updateTrackStats`/`touchGeometry`→geometry, `deleteTrack`/`restoreTrack`→deleted); a new
    edit path that bypasses these won't sync — stamp it. The device id lives in the DB
    (`SyncMeta`).
  * **Merge (`RideDoc.merge`)** is per-part last-writer-wins over a total order (clock, then a
    content tie-break), so it's commutative + associative and phones converge in any order. An
    edit newer than the deletion clears `deletedAt` **without rewriting the deleted clock** —
    rewriting it made the result order-dependent (caught by the "order independent" unit test).
    Comparison keys use `\u0001` as separator so a missing clock sorts *below* real ones (a `|`
    separator sorted it above — conflict resolution was inverted until a test caught it). A
    purged copy beats an unpurged one with the same geometry clock (the purge spreads); restore
    re-stamps geometry so restored points beat a purged copy.
  * **Server layout — no shared index:** `rides/<startSec>~<deviceId>.json.gz` (each device
    writes only its own file names) + `profiles/<deviceId>.json`. A round (`SyncService`):
    PROPFIND → download only files whose ETag changed (cache: `SyncRemoteFiles` with the
    file's points-less doc) → merge into the DB (`LocalRideStore.apply`) → upload a ride only if
    no remote file already has exactly its signature → delete other copies the merged state
    `covers`, with `If-Match` so a copy changed meanwhile survives. Steady state is one file per
    ride. Unfinished rides (`endedAt == null`) and anything during recording are never synced.
    A remote copy of a ride that is **open** locally (a continued ride — finished and synced,
    then reopened — interrupted before it stops again) is skipped without caching its ETag
    (`LocalRideStore.openKeys`): `rides()` doesn't list open rides, so applying the copy
    would insert the ride a second time.
  * **When:** only while the app is open (no background scheduler, by decision): startup (after
    `SyncController.startupDelay`, behind GPS), native network-change events (`cycle/network`
    EventChannel — `ConnectivityManager.registerDefaultNetworkCallback` in `MainActivity.kt`,
    `NWPathMonitor` in `AppDelegate.swift`, both registered only while foregrounded), app
    resume, ride stop, "Sync now"; debounced 30 s, single-flight. Each round first probes the
    configured addresses in order (primary/LAN, then optional fallback/public) with a ~3 s
    PROPFIND; none answering = `SyncUnreachable`, shown quietly, not as an error.
  * **LAN servers:** plain `http://` only with the explicit "Allow http" switch; self-signed
    TLS by pinning the cert's SHA-256 (`WebDavClient` `badCertificateCallback`, fingerprint
    shown in a trust dialog). `dart:io` sockets aren't subject to Android's network-security
    config or iOS ATS; iOS needs `NSLocalNetworkUsageDescription` (Info.plist) for LAN hosts.
  * **Safety backups:** `backups/cycle_backup_pre_first_sync_…` before a device's first sync;
    `cycle_backup_auto_…` (at most daily) before a round that would delete/replace data on the
    phone; only the `auto` ones are pruned after `retentionDays`.
  * **Same name = same bike.** Bikes created separately on two phones have different ids
    (timestamp ids), so the first real sync showed every bike twice on every phone.
    `ProfilesDoc.merge` now merges live profiles with the same normalized name (trim +
    lowercase) into the smallest id and records the others as `aliases` (synced, only ever
    added to; chains resolved by `ProfilesDoc.resolve`). Profiles sync **before** rides each
    round; rides are read through the aliases (`SyncService._aliased`) and the DB is remapped
    with `remapBikeProfiles`, **without** stamping the bike clock (same bike, new id — stamping
    would make every phone re-upload every ride). Add/rename to an existing name is refused in
    `BikeProfilesController` for the same reason.
  * **Sensors sync by name** (`lib/core/sensors/sensor_catalog.dart`). A BLE id isn't portable:
    Android's is the sensor's address (same on every Android phone), iOS gives each iPhone its
    own random UUID. So the synced `SensorCatalog` (inside the profiles file) is keyed by
    `KnownSensor.keyOf(name)` (trim + lowercase; sensor names carry serials) with name, kinds,
    `address` (only when an Android phone paired it — `sensorIdsPortableProvider`), clock and a
    `removed` marker. A bike's choice syncs as `BikeProfile.sensorKeys` + `sensorsClock` (its own
    part, merged independently of name/colour); each phone derives its local `sensorIds` from
    it (`SensorConnectionController._reconcileBikes`, no clock). Android links catalog sensors
    with an address immediately (no scan); iOS links them when a **manual** scan finds the name
    (`_linkKnown`) — never a background scan (GPS radio, see BLE section). Remove = synced
    removal. Pre-sync sensors/choices are adopted with an epoch-0 clock (`_adoptLegacy`), so
    any real choice wins. The UI path for a bike's sensors is `setBikeSensors` (stamps a clock,
    keeps names of sensors only another phone has linked); `setSensorIds` is local-only.
  * **Bike profiles** sync name/colour/deletion (`ProfilesDoc`, per-profile clock) and the
    per-bike settings (own part, `settingsClock`) but not `sensorIds` (sensor ids differ per phone — see sensor sync above) or the active profile. A
    fresh install's untouched "Bike 1" is dropped on its first sync if the server already has
    profiles and no local ride uses it. **A settings tie (same clock) goes to the longer JSON
    first** (`ProfilesDoc._settingsKey`, 0.30.0): an older app parses the settings, drops
    keys it doesn't know (a bike's `tyre`, newer home tiles) and writes them back under the
    same clock — by content alone that shorter copy won (`}` sorts after `,`), so one phone
    not yet updated erased the field on every phone. A real edit always has a newer clock.
    A new `BikeSettings` field is therefore safe against older phones; it only reaches them
    once they update.
  * **Saved routes** (`lib/core/sync/route_sync.dart`, `SyncService._syncRoutes`, run *after*
    the rides so a route problem never holds them up): `routes/index/<deviceId>.json` per
    device (a `RoutesIndex`:
    name + `nameClock`, deleted + `deletedClock`, earliest `importedAt`), read every round
    and merged like the profiles (commutative/associative, a deletion wins a clock tie); each
    live route's GPX once at `routes/gpx/<id>.gpx.gz`. A live route a phone lacks is
    downloaded (if nobody uploaded it yet, a later round gets it), one the server lacks is
    uploaded — which also repairs a delete that raced with a re-import — and a deleted
    route's GPX file is removed (a deletion from another phone takes the daily `auto` safety
    backup first, since the GPX goes here too). `SyncResult.routesReceived/routesSent` count
    GPX transfers. List and sync read `SavedRouteInfo` (no GPX column — they're often several
    hundred KB each); the GPX is loaded by id only to follow or upload one.
    Backup import also adds saved routes the phone doesn't know (never revives a deleted one).
  * **Chains** (0.13.0) travel **inside the profiles file** (`ProfilesDoc.chains`, a
    `ChainLog`, key `chains`, written only when non-empty — an older app ignores it and keeps
    writing its file without it, which loses nothing since every phone merges all files).
    Loaded/saved through `SyncService.loadChains/saveChains`; `ChainLogController.replaceFromSync`
    **merges** the result over the current log (an edit made during the round survives).
    A chain's `bikeId` is read through the bikes' aliases like a ride's. See "Chains" below.
  * **Wheel sets** (0.31.0) the same way: `ProfilesDoc.wheels` (a `WheelLog`, key `wheels`,
    only when non-empty), `SyncService.loadWheels/saveWheels`,
    `WheelLogController.replaceFromSync` merges. See "Wheel sets" below.
  * Tests: `test/support/fake_webdav_server.dart` (real sockets, ETag/If-Match) drives
    multi-phone convergence (`sync_service_test.dart`), widget tests and the emulator GUI test
    (`integration_test/sync_test.dart`). Widget tests must set `HttpOverrides.global = null` —
    flutter_test answers every real HTTP request with 400 otherwise.
* **GPX:** `gpx` package — used for both ride export [M4] and follow-route import [M5].
* **Follow route [M5]:** `lib/features/routing/` — parse a GPX into a `FollowRoute`
  (cumulative distances), `RouteNavigator` does nearest-segment projection for
  cross-track/off-route + remaining distance (pure Dart, unit-tested). The route shows as a
  dashed-blue overlay on the map with a nav banner (name · km left · OFF-ROUTE). Import is
  **folder-based, not a system picker**: users drop `.gpx` files into the app's
  `routes/` folder (Android external files dir / iOS documents) and pick from an in-app list;
  a bundled `assets/routes/monaco_loop.gpx` is the "Follow demo route". We deliberately do
  **not** use `file_picker` — see Known gotchas.
  * **Saved routes** (0.6.0, schema v6, `SavedRoutes` table): every route the rider follows
    from a file (routes folder, or opened/shared from Komoot etc.) is kept with its raw GPX
    (`FollowRouteController.followAndSave`); the demo route isn't. `/routes`
    (`SavedRoutesScreen`, "Saved routes…" in the follow menu): tap = follow under the saved
    name (`followSaved`), Rename, Delete (Undo snackbar = `saveRoute` again), Delete all.
    **Id = `FollowRoute.fingerprint`**, a SHA-256 of the parsed points rounded to
    microdegrees, so the same tour exported twice (other name/timestamps) or imported on two
    phones is one route; re-importing keeps the stored name (it may have been renamed).
    Delete keeps a GPX-less marker row (like a purged ride) so sync can spread it.
    **`saveRoute` stamps `deletedClock` on every import**, not just on delete: the newest of
    "deleted" and "imported again" wins across phones.
  * **The followed route survives a restart** (0.7.0): every change goes through
    `FollowRouteController._set` and is remembered in `SyncMeta` (`followed_route` = saved
    route id or `demo`; local, not synced; cleared by "Stop following"); `main()` calls
    `restore()` once after `runApp`. Restore applies only if nothing was followed meanwhile
    (`_changes` counter) — on a cold start from Komoot the opened GPX must win over the
    restored one. A route deleted since (here or via sync) isn't restored and is forgotten.
* **Keep-awake:** `wakelock_plus` — note this is `FLAG_KEEP_SCREEN_ON` on the activity
  window, NOT a `PowerManager` wakelock, so it is inert while the app is backgrounded and
  dies with the process; there is nothing to "leak" and no battery to save by releasing it
  on pause. It has **more than one owner** (a recording ride, an in-flight map download), so
  `ScreenWakeService` reference-counts by owner key and only calls the platform on a
  transition — a single global flag meant `RecordingController.stop()` released the screen
  out from under a running region download (screen sleeps → OS suspends the app → download
  drops, resuming from its `.part` file only on retry).
* **Rain radar** (0.18.0; DWD first since 0.32.0): **DWD**'s radar composite RV from its
  map server `maps.dwd.de` where it reaches, EUMETNET's **OPERA** European composite beyond
  it (both CC BY 4.0, no account, no key), not RainViewer — see the milestone entry for why
  and how.
* **Weather (TEMP tile 0.19.0, radar snow 0.20.0, along the route 0.21.0, per ride 0.27.0):** **Open-Meteo**'s forecast API (no key, data CC BY 4.0,
  in Germany DWD's ICON-D2) — for a ride older than 60 days its **Historical Forecast API**
  (`historical-forecast-api.open-meteo.com`, the same models' archived hours, 2021 → the last
  few hours). Its free tier is **non-commercial only** ("apps that do not
  have subscriptions or advertising"; donations allowed) — it fits the store decision below
  and must be revisited together with it (paid plan, or DWD data via Bright Sky).

Code is organised under `lib/` as `core/` (services, models, metrics, utils) and
`features/<feature>/` split into `presentation/` · `application/` (Riverpod) · `domain/`.
Services (location, screen-wake, …) sit behind interfaces so tests inject fakes.

## Development environment

This machine has no local Flutter/Android SDK; the toolchain runs in a container.

* **Toolchain image, pinned:** `cycle-flutter:<version>` (Flutter **3.50.2**), built from
  `.devcontainer/flutter.Dockerfile` — cirruslabs' `flutter:3.44.0` image (Android SDK +
  JDK) with its Flutter clone switched to the official release tag. cirruslabs **stopped
  publishing Flutter images after 3.44.0** (their `stable` is stuck there), hence the own
  layer. `tool/fl` builds it on first use. The build argument is `CYCLE_FLUTTER_VERSION`, not
  `FLUTTER_VERSION`: the base image sets `ENV FLUTTER_VERSION=3.44.0`, and an inherited ENV
  wins over an ARG of the same name — the first build silently "switched" to 3.44.0.
  **Raising Flutter = three places together:** `FLUTTER_VERSION` in `tool/fl`, the
  `FROM`/default in `.devcontainer/*Dockerfile`, and `flutter-version` in CI — then
  `docker build -t cycle-flutter-dev .devcontainer` for the emulator image.
* **Devcontainer / emulator image:** `.devcontainer/Dockerfile` → `cycle-flutter-dev` (the
  toolchain image + Android emulator + API-34 system image + a `cycle_test` AVD, with
  `/dev/kvm` passthrough).
* **Run any command via the wrapper** `tool/fl`, e.g.:
  * `tool/fl flutter pub get`
  * `tool/fl flutter analyze`
  * `tool/fl flutter test`            (unit + widget tests — host VM, no device)
  * `tool/fl flutter test integration_test`   (GUI tests — needs the emulator image)
* Caches live in gitignored `/.cache/` so they persist between runs.
* **iOS cannot be built/tested on this Linux host** (needs macOS/Xcode). Keep all Dart
  code and `ios/` config cross-platform. iOS builds come from **GitHub Actions**
  (`.github/workflows/build.yml` `ios` job, `macos-latest`, free since the repo is public):
  an **unsigned** `.ipa` artifact (`ios-ipa-unsigned`) that the user signs with a **free
  Apple ID** and installs over USB from Linux with **Impactor** (Flatpak
  `dev.khcrysalis.PlumeImpactor`); full steps in `docs/ios-sideload.md`. Free signing expires
  after **7 days**: re-install the same `.ipa` over the top (data is kept, the same rule as
  `adb install -r`) and never tell the user to delete the app. Test iPhone: **iPhone 12 mini**.
  **Apple's login needs a patched signer** (since 2026-12, stock Impactor 2.7.3 gets 503 /
  -20970 / -22406 even with the right password): `tool/plumesign/build.sh` builds it into
  `.cache/plumesign-patched/` (why and what: its header), `tool/plumesign/run.sh account login
  -u <Apple ID>` logs in (the user, in a real terminal), and `tool/install` signs with it when
  it's there — the login only works with the copy that made it. A made-up account only tests
  the first login step. Drop it once a newer Impactor logs in by itself.
  The `test` job (analyze + tests) gates the `ios`/`android` jobs, so a lint failure silently
  means no iOS build; `third_party/**` is excluded from analysis for that reason.
  **CI's Flutter is pinned** (`flutter-version` in all three jobs, **3.50.2** since 0.17.2;
  3.47.9 in 0.17.1): with plain `channel: stable` it silently moved to 3.50 under an
  unmigrated app — 64 analyzer notices, a failed `test` job, no iOS build for 0.17.0. Raise
  it deliberately, with the local toolchain (see above), after analyze + tests + an iOS
  install pass on the new version.
  CI runs on **every push to any branch** (no `pull_request` trigger — it doubled every run
  for a branch with an open PR; the PR shows the push run's checks), skipped only for pushes
  that touch nothing but `docs/**`/`*.md`. Artifacts keep 30 days.
* **Release signing (stable key):** release builds are signed with a fixed key
  (`android/app/cycle-release.jks` + `android/key.properties`, **both gitignored**) wired in
  `android/app/build.gradle.kts`. This lets a release APK be updated in place (`adb install -r`)
  **without uninstalling**, so downloaded maps + other app data survive updates. Back up the
  keystore — losing it forces an uninstall to update again. The build falls back to the debug
  key when the keystore is absent (so a fresh clone still builds).

## Name & logo (decided 2026-10-17)

The app is called **Radl** (Bavarian for bicycle; *Rad* = wheel). It was "Cycle" until 0.4.0.
**Deliberately still "cycle":** the Android `applicationId`/namespace `com.cycleapp.cycle`
(changing it would make a separate app — no in-place update, data left behind), the Dart
package name, the repo, and the sync folder `SyncService.root = 'Cycle'` (renaming it would
split sync between phones on old and new versions). Everything user-visible says Radl.
**Logo:** a bike wheel that is also a speedometer — white tyre, 24 laced spokes, an orange
speed arc and a tapered needle on a near-black ground (chosen over phone-shaped concepts:
one shape stays readable at 24 px). **Single source of truth: `tool/gen_icons.py`** writes
the master SVGs (`assets/branding/`) and the Android vector drawables — adaptive icon
foreground + monochrome layer (API 26+, `mipmap-anydpi-v26/ic_launcher.xml`) and the
status-bar icon `ic_stat_radl` used by the recording notification (manifest meta-data
`com.cycleapp.cycle.notification_icon`; without it the plugin used the launcher icon, a white
blob). `tool/gen_icon_pngs.sh` (host: headless Firefox + ImageMagick, because ImageMagick's
own SVG renderer drops strokes) renders the legacy Android PNGs, every iOS AppIcon size
(opaque `PNG24:` — iOS rejects alpha) and the store icons (`assets/branding/store/`). Never
hand-edit the generated files.

## Store release & monetisation (decided 2026-10-16)

Preparing for Google Play + the App Store. **The app stays free with no in-app purchases,
ads or subscriptions; donations happen outside the app only** (GitHub/website). Reason: any
in-app earning (even an IAP tip jar) most likely makes the publisher a "trader" under the EU
Digital Services Act, and the stores then show their address and phone to EU users. A free
app with no in-app monetisation can be listed as a non-trader. So: **don't add IAP/tips, ads, or a
donation link/button inside the app** (Apple only allows external donation links for
registered nonprofits; mentioning one in the store listing is risky too). Revisit only
together with an address service (ladungsfähige Anschrift) — and with the weather: Open-Meteo's
free API (TEMP tile) is for non-commercial apps only.
**Donations and feedback (decided 2026-12-14): both on the GitHub page, only the feedback
linked from the app.** Donations: **GitHub Sponsors** (`.github/FUNDING.yml` → the repo's
"Sponsor" button, shown once Sponsors approves the profile and *Sponsorships* is ticked in the
repo settings; README "Supporting Radl"). Feedback: the **issues page** with three issue forms
— Problem (`bug`), Idea (`enhancement`), Question (`question`), blank issues off
(`.github/ISSUE_TEMPLATE/`); both stores' support URL. The app's Settings → About has
"Questions, ideas, problems" (issues) and "Source code" (repo), URLs in
`lib/core/project_links.dart` — **never a sponsor/donate link there** (a widget test checks
About for one). GitHub reads FUNDING.yml and the forms from `main` only.
**OSM attribution (ODbL):** every map view shows `OsmAttribution` ("© OpenStreetMap
contributors", taps open openstreetmap.org/copyright via the `cycle/oauth` `openUrl` channel)
— home map **below** the bottom stats (`osmCreditLayout`): on iOS centred in the see-through
home-indicator strip; on Android just **above** the navigation bar with the stats moved up,
because the bar is opaque and `viewPadding.bottom` reports it like the iPhone strip (0.5.1
treated both as free space and hid the credit behind the A33's button bar); `RideMap`
bottom-left — plus a credit tile in About. A new
map view must show it too.
Store-readiness work so far: Komoot upload removed (unofficial API), iOS volume keys removed
(guideline 2.5.9), Elements map themes replaced by mapsforge's LGPL ones (licence). **The
plan, with every step still open and who does it, is `docs/store-launch.md`** — tick items
off there as they land. Still open: open-source licences screen, OpenAndroMaps permission for in-app downloads, a store build
without `MANAGE_EXTERNAL_STORAGE`, privacy policy (it must name what leaves the phone: the radar's
tiles — DWD's ~250 km ones from maps.dwd.de (its newest time asked at a fixed point in the middle of
Germany), EUMETNET's 1024 km ones beyond DWD's coverage — the TEMP/WIND tiles' and the dot's wind arrow's ~2 km position + height to Open-Meteo, the radar
snow's grid-cell centres (≥ 0.05°, where the radar or its forecast shows rain in the area shown) to Open-Meteo, the
followed route's points every 5 km (~2 km grid) with their heights to Open-Meteo for the WEATHER tile,
and with "Weather for rides" on every ride's places every 10 km (~2 km grid) with heights and its
hours — past rides too — to Open-Meteo; the motion sensors' readings stay on the phone, only a
ride's per-point forward force goes with the ride to the rider's own sync server).
**Licence: GPL-3.0-or-later** (`LICENSE` is the verbatim FSF text, so GitHub detects it; keep
it that way) **plus one GPL §7 additional permission in `NOTICE.md`**: app-store
distribution (the App Store's terms add restrictions the GPL forbids; allowed as long as the
Corresponding Source stays public). A second one, for linking with flutter_blue_plus, was
dropped when that library was replaced by universal_ble. Only valid while the user is the sole copyright holder of
the app code: before accepting outside contributions, get them under the same permissions
(e.g. a short CLA or a contributor note). A new dependency must be GPL-3.0-compatible (MIT,
BSD, Apache-2.0, LGPL, MPL-2.0 are fine; GPL-2.0-only and "non-commercial" licences are not)
or needs its own exception — list it in `NOTICE.md`'s third-party table.

## Milestone progress

* **M1 — Skeleton & always-on dashboard:** done. Live speed/avg/max/distance/time from GPS,
  start/stop + wakelock. **UI later consolidated (post-M4):** the home screen is now a single
  combined view — a full-screen map with the recorded track + location dot and the 5 ride
  stats as semi-transparent overlay boxes (SPEED/TIME top, DIST/AVG/MAX bottom). The separate
  metric-only dashboard was removed. Since 0.9.0 the tiles are arranged per bike (see "Home
  screen layout" below). An earlier editable dashboard used a package that hung on-device;
  the editor is built from first-party widgets instead — don't bring such a package back.
  `lib/features/map/presentation/map_screen.dart` is the home.
  * **Map-follow camera:** the first GPS fix sets a riding zoom (16); later fixes use
    `MapModel.moveTo` (re-centre, **keep the user's zoom/rotation**) — `setPosition` with a
    fixed zoom on every 1 Hz fix snapped a manual zoom back. Before any GPS fix the camera sits
    on the active map's bounding-box centre (see the camera gotcha), re-centring when a
    different map loads.
* **M2 — Offline map + region download manager:** done. Mapsforge map screen (dark theme,
  live location marker) + OpenAndroMaps "Manage maps" downloader (download with progress,
  delete). Bundled `monaco.map` demo. Host + emulator GUI tests green.
  * **Getting maps: through OpenAndroMaps' own page, never a built-in list.** Their terms
    forbid direct links to their map files, so the old generated catalogue (every region with
    its download URL) was **removed — don't bring one back**. Manage maps opens
    openandromaps.org/en/downloads in the browser; the rider taps the **"Others" install
    button** (`mf-V4-map://ftp.gwdg.de/pub/misc/openstreetmap/openandromaps/mapsV5/…/X.zip`, the
    link their site offers to any Mapsforge-v4 app); the browser hands it to Radl (Android
    intent filter for `mf-v4-map` **and** `mf-V4-map` — Android matches schemes
    case-sensitively and the site writes the capital V; iOS `CFBundleURLTypes` +
    `IncomingMapLinks` in `AppDelegate.swift`) over the `cycle/incoming_map` channel; Dart
    checks it on resume (`map_screen` `_checkIncomingMapLink`). `parseMapInstallLink` (pure,
    unit-tested) accepts **only** that host and the `mapsV5/` path with a plain file name —
    any web page can fire such a link, so nothing else may download — and explains the
    `pois/…Poi.zip` button instead. Nothing downloads without the rider confirming
    (`confirmAndDownloadMapLink`); an installed map isn't overwritten (the renderer may have
    it open — delete first). The region id is the zip's stem, the same ids the old catalogue
    used, so earlier downloads stay recognised; names come from `mapDisplayName`.
    **iOS:** the app uses a scene delegate, and Flutter 3.44's `FlutterSceneDelegate` keeps
    `scene(_:willConnectTo:)`/`openURLContexts` out of its public header, so a Swift subclass
    can neither override nor call them — hence the `addSceneDelegate` registration instead.
    Verified end to end on the emulator (real link → dialog → 34 MB Andorra download →
    installed); the iOS path is unverified until tried on the iPhone.
  * **Which map is displayed** (only one renders at a time — no multi-datastore in this
    mapsforge port): `pickMapPath` (pure, unit-tested) chooses the user's manually picked map
    (`AppSettings.selectedMapFileName`) if still installed, else the **smallest installed map
    whose bbox contains the current GPS position** (most local detail when regions overlap, e.g.
    Bayern inside Alps), else the first installed map. `chosenMapPathProvider` feeds
    `activeMapModelProvider` a *stable* path so the map reloads only when the choice actually
    changes (not every 1 Hz fix); `installedMapBoundsProvider` reads each map's bbox once via
    `MapRenderService.boundsOf`, which reads the **16-byte bbox straight from the mapsforge
    header** (offset 44, four big-endian int32 microdegrees) — it must NOT
    `Mapfile.createFromFile` each map just for metadata: opening/indexing a multi-GB region in
    an isolate for every installed map (on top of the display map) froze the app on a real
    device with the Alps + Bayern maps. A `map_outlined` app-bar picker (`_MapPickerMenu`, shown
    only with ≥2 maps installed) offers "Automatic (by location)" + each installed map.
  * Downloads are **streamed to a `.zip.part` file on disk** with back-pressure
    (`IOSink.addStream`, not a `sink.add` loop) — nothing is held in memory (region zips reach
    ~2.9 GB; ~3.7 GB extracted). **Resumable** via HTTP `Range`: an interrupted download (screen
    locked → OS suspends the app) resumes on retry instead of restarting. The `.map` is
    **stream-inflated** out of the zip with dart:io's native zlib (the `archive` package's
    `writeContent` buffers the whole decompressed output in RAM → OOM on big maps; we use
    `archive` only to read the central directory, then `ZLibDecoder(raw:true).bind` + `addStream`
    the entry's byte range to disk). `android:largeHeap` set for headroom. Screen kept awake
    during a download.
  * **Storage:** new maps go to a removable **SD card** when present (app-specific external
    dir, no permission, removed on uninstall), else internal; installed maps are listed across
    all volumes. The Manage-maps screen shows where maps are stored.
  * **Errors** are classified to a short reason (no connection / not enough space / server
    error (HTTP nnn) / …) shown in the row instead of a generic "Download failed".
  * NOTE: `INTERNET` permission lives in the MAIN manifest (was only in debug/profile, so
    release builds had no network) — see Known gotchas.
* **M3 — BLE sensors:** done. Scan/pair screen + live HR/cadence/power on the dashboard;
  GPS+BLE speed fusion (BLE wheel speed preferred when fresh). GATT parsers, CSC calculator
  and fusion unit-tested; emulator GUI test uses a fake BLE backend (emulators have no BLE,
  so real-sensor/Garmin verification needs a physical device).
* **M4 — Recording & track DB:** done. `drift`/SQLite (`tracks` + `trackPoints`); recording
  persists a point per GPS sample with sensor values and finalises stats on stop; Rides list
  + detail (stats, route-sketch, elevation chart) with GPX export. The Rides list also shows
  rolling **week/month/year summary cards** above the ride list (rides count, distance, time;
  `lib/core/utils/ride_summary.dart`, pure + unit-tested). **Backup & restore** (Settings →
  Backup & restore, `lib/core/services/backup_service.dart` +
  `lib/features/backup/`): exports the whole ride DB to a portable `.sqlite` snapshot
  (`VACUUM INTO`, so it's a live consistent copy without closing the DB) into the app's
  external files folder (adb/USB/Files-app reachable, no root needed); import **merges** by
  matching `startedAt`, so re-importing or importing on a phone that already has some of the
  same rides is safe. Moving a backup to another phone goes through the **OS share sheet**,
  not an in-app cloud integration: a "Share" action per backup hands the file to
  `ACTION_SEND` (`cycle/share` native channel + a `FileProvider`, `android/app/src/main/res/xml/file_paths.xml`)
  so the user picks whatever app (OneDrive, Drive, email, Bluetooth, …) to send it through —
  that app handles its own login, so Cycle itself has zero OAuth/account plumbing. Receiving
  is symmetric: opening/sharing a `.sqlite` into Cycle (`cycle/incoming_backup` channel +
  manifest intent-filters, mirroring the GPX open/share handling below) auto-imports it on
  resume. (An earlier direct-OneDrive OAuth integration — Azure app registration, PKCE,
  Microsoft Graph API — was built, tested, then deliberately dropped in favour of this: the
  Azure registration/tenant setup was disproportionate ceremony for what is fundamentally a
  personal file transfer between two owned phones, and the share-sheet works with *any*
  storage app, not just OneDrive.) DB/GPX/persistence
  unit-tested; list/detail widget-tested; record→stop→Rides verified on the emulator.
  **Background recording (real foreground service).** `flutter_foreground_task` was
  originally removed here — its engine-startup registration caused a main-thread ANR on
  Android 14 — and recording ran on the wakelock alone (screen-on only) for a while. It's
  since been **re-added and wired in** (`lib/core/services/fg_task_recording_service.dart`,
  `FgTaskRecordingService`, the default `recordingForegroundServiceProvider`): a real
  Android foreground service (persistent notification, `location` service type) starts on
  `RecordingController.start()`/`resume()` and stops on `stop()`, so the OS won't reclaim
  Cycle for RAM while backgrounded mid-ride. The ANR is avoided by starting the service
  **without a `callback`/`TaskHandler`** — that's what makes the plugin spin up a second
  Flutter engine/callback dispatcher, which is what caused the original hang; without one,
  we only keep the *main* isolate's process alive, no background Dart execution needed.
  Verified on a real device (Galaxy A33): start/stop round-trip cleanly via the volume-key
  path, the service starts/stops with no ANR, and the process survives being backgrounded.
  `NoopRecordingForegroundService` remains for tests/platforms without it.
* **M5 — Follow track (GPX):** done. Import a GPX (folder-based, see tech stack), load the
  bundled demo route, or **open/share a `.gpx` into the app** (Android intent-filters +
  native `MainActivity` `cycle/incoming_gpx` MethodChannel → `IncomingGpxService`; iOS:
  GPX document type + `IncomingGpx` in `AppDelegate.swift`, a scene-lifecycle plugin like
  `IncomingMapLinks` that reads the file as it arrives — security-scoped for Files-app
  open-in-place, and deletes iOS's `Documents/Inbox` copy, since Documents is visible in
  Files; unverified on the iPhone until tried there). Slim dashed-blue route
  overlay + nav banner (name · remaining km · OFF-ROUTE · ghost ±delta).
  `FollowRoute`/`parseGpxRoute`/`RouteNavigator`/`GhostRider` all unit-tested; follow-route
  GUI test on the emulator; build + follow + ghost + open-intent verified via `tool/demo`.
  **Ghost rider:** `GhostRider` replays the GPX's own timestamps when present, else paces at a
  default target speed (25 km/h); translucent marker + ahead/behind delta, active only while
  recording. **Live metrics now only accumulate while recording** (TIME/dist/avg/max stay 0
  until Start; current speed still shows). Also fixed a mapsforge GPS-follow drift here — see
  the vendored patch in tech stack/Known gotchas.
* **M6 — Upload → Apple Health (no direct uploads any more).** The original M6 built direct
  Strava (official OAuth2 API) and Komoot (unofficial login) uploads; **both were removed**.
  Komoot: private endpoints with the rider's password, against Komoot's terms and App Store
  guideline 5.2.2. Strava (0.5.0): since June 2026 a Strava API app needs a paid Strava
  subscription and is capped at 10 athletes without Strava's review — no fit for a free public
  app — and **Strava does NOT import from Health Connect** (its Android integration only sends
  out), so there is no Android equivalent. `forgetRemovedLogins()`
  (`lib/core/services/removed_logins.dart`, run from `main()`) deletes credentials/tokens older
  builds saved. `cycle/oauth` survives only for `openUrl` (Nextcloud login, OpenAndroMaps, OSM
  credit); its `consumeRedirect` and the `cycle://` redirect scheme are gone. GPX export stays.
  **Apple Health (iOS):** Settings → Apple Health → "Save rides to Apple Health"
  (`AppSettings.saveToAppleHealth`, off by default; turning it on calls `requestAccess` and
  stays off unless iOS reports write access), plus a "Save to Apple Health" action on each
  ride. `RecordingController.stop()` calls `AppleHealthExporter.saveIfEnabled` unawaited (never
  throws, never delays stopping). A ride becomes an `HKWorkout` (cycling, outdoor; distance +
  heart-rate samples; `HKMetadataKeyExternalUUID` = `radl-ride-<startSec>`, the sync identity)
  with its GPS route via `HKWorkoutRouteBuilder` (`AppleHealth` in `AppDelegate.swift`,
  `cycle/health` channel; `healthRideFrom` builds the payload, pure + unit-tested). Write-only:
  no read permission, so duplicates are prevented by remembering saved ride ids in prefs
  (`apple_health.saved_rides`), not by querying Health. Strava imports it from Apple Health
  (Strava → Settings → Applications, Services, and Devices → Health); whether the route comes
  along is Strava's side. **Entitlement:** `ios/Runner/Runner.entitlements`
  (`com.apple.developer.healthkit`, `CODE_SIGN_ENTITLEMENTS` on the Runner configs). CI builds
  unsigned, which embeds no entitlements, and the sideload signer (Impactor) enables App ID
  capabilities only from the entitlements it finds in the binary — so CI ad-hoc signs
  `Runner.app/Runner` with that file (`Embed entitlements (ad-hoc)` step). Impactor's
  free-account blocklist doesn't include HealthKit, but whether Apple grants it to a free
  Apple ID is only proven on the phone.
* **M7 — Physical buttons & polish:** done. **Volume-key start/stop:** native `MainActivity`
  intercepts VOLUME_UP (start) / VOLUME_DOWN (stop) in **`dispatchKeyEvent`** (NOT `onKeyDown`
  — a FlutterActivity routes keys through the FlutterView first, which swallows the volume keys
  before `onKeyDown`; `dispatchKeyEvent` is the activity's first look, before the view hierarchy
  / default volume handling) and routes them over the `cycle/hardware_buttons` MethodChannel
  (plugin-free). Consumes both down+up (ignores key-repeat) so the volume neither changes nor
  shows its UI. `HardwareButtonService`/`HardwareButtonController` toggle recording, gated by a
  setting. **Foreground+screen-on only** (capturing keys with the screen off needs a media
  session / accessibility service — out of scope).
  **Volume keys are Android-only.** iOS has no public API to intercept them
  (`AVCaptureEventInteraction` needs a running camera session). An earlier iOS workaround —
  pin the media volume at 0.5 via an off-screen `MPVolumeView` and KVO-observe
  `AVAudioSession.outputVolume` — worked, but **was removed because it breaks App Store
  guideline 2.5.9** (apps must not alter the volume buttons). Don't bring it back for store
  builds. `volumeKeysSupported` (Android only) gates the settings switch and the
  `setEnabled` call (`HardwareButtonController` never sends it on iOS). iOS's `HardwareButtons`
  in `AppDelegate.swift` now only serves the proximity half of the `cycle/hardware_buttons`
  channel.
  **No Start/Stop button (0.12.0): tap TIME.** The TIME tile is the on-screen start/stop
  (`HomeOverlay._tile` → `RecordingController.toggle`, i.e. a manual start that may continue a
  ride; long-press still edits the layout, and editing taps never toggle). Its icon
  (`RideActionIcon`, from `timeStat`'s `RideState`) is **what a tap does**, like a button's:
  green triangle = start while stopped, red square = stop while recording **and** while
  auto-paused (a tap stops; the ride resumes by itself on moving, and the amber PAUSED label
  shows the state); none during a battery test. 0.12.0 showed the state instead (red square
  while stopped, yellow bars paused), which the user found read the wrong way round. The
  icon keys stay per state (`rideState_<name>`) for tests. It sits right of the time
  (`MapStat.trailing`; 0.12.0 had it before the time). It replaced a full-width button that
  was hidden while a hands-free control that can stop was on (`showStartStopButton` /
  `startStopButtonVisible`, removed; the stored pref is ignored) — which forced the iOS
  proximity hold on to get rid of it, though that hold is what caused accidental stops.
  Because TIME is now the only touch control, **the last TIME tile can't be removed or
  replaced** (`HomeLayout.canRemove`; the bin says "TIME stays", a tap in the editor explains)
  and `HomeLayout.fromJson` puts it back into a layout saved without it (before 0.12).
  **Glove-friendly extras (both opt-in, `AppSettings`):** (1) **proximity hold** (iOS only,
  `proximityHoldSupported`): native forwards raw covered/uncovered edges as `onProximity` over
  the same channel (`UIDevice.isProximityMonitoringEnabled`, active only while foreground +
  enabled); the "covered ≥2s, once per cover" rule is Dart (`lib/core/controls/
  proximity_hold_detector.dart`). A hold starts a ride; **stopping takes two holds** (0.12.0,
  `ProximityStop` in `hardware_button_providers.dart`): the first arms the stop (one buzz,
  `RideFeedback.stopArmed`, plus a countdown snackbar on the home screen), and only a
  second hold within 6 s (`proximityStopWindowProvider`) stops — "once per cover" makes the
  rider take the hand away in between. A single hold used to stop the ride, and hovering
  over the phone did that by accident; an unconfirmed stop just runs out. A stop by any
  other way disarms it. `integration_test/hand_over_screen_test.dart` runs the gesture on
  the emulator with `debugDefaultTargetPlatformOverride = iOS` and the fake sensor.
  (2) **auto-start** (`lib/core/controls/auto_start_detector.dart` + `AutoStartController` in
  `features/dashboard/application/auto_start_providers.dart`, watched by the map screen):
  ≥8 km/h (the active bike's start speed since 0.8.0) sustained 5s on the shared GPS
  stream (no extra GPS cost) starts a ride; after a
  ride it stays disarmed until <3 km/h (or half the start speed, if lower — a hiking
  profile) for 60s, so stopping while rolling doesn't instantly
  restart. Stop stays manual.
  **Vibration confirmation** (`AppSettings.vibrateOnStartStop`, default on): `RecordingController`
  calls `_confirm(RideFeedback…)` — started = 1 pulse, stopped = 2, bike switched via
  `cycleBikeProfile` = 3 — at the *start* of `start()`/`stop()` (unawaited, after the
  already-recording guard), so it's felt instantly for every trigger (volume, proximity hold —
  where it's the "you can take your hand away" cue, since the screen is dark — auto-start, the
  TIME tile). Not on `resume()` (automatic crash recovery). Native `cycle/haptics`
  `vibrate(n)`: Android `VibrationEffect.createWaveform` (350 ms on / 250 ms off, `VIBRATE`
  permission); iOS repeats `kSystemSoundID_Vibrate` every 0.6 s — the strongest buzz an app can
  trigger (a Taptic impact or Flutter's `HapticFeedback` is too subtle to feel through a
  handlebar mount). Front-camera gestures and accelerometer "knock" detection were
  considered and rejected (camera battery/heat/indicator; handlebar vibration false triggers).
  **Settings screen** (`/settings`, gear in the map app bar):
  units (metric/imperial — wired through `formatSpeed`/`formatDistance` into the live stats)
  and the volume-key toggle. Wheel circumference (pushed to the CSC calculator via
  `SensorService.setWheelCircumference`), auto-pause and auto-start are per-bike settings
  since 0.8.0 (see bike profiles). `AppSettings`/`SettingsStore` on `shared_preferences`. Verified:
  unit/widget tests incl. the volume-key→recording wiring; on the emulator the injected
  `adb input keyevent KEYCODE_VOLUME_UP/DOWN` starts/stops a recording **and the media volume
  stays unchanged** (proving interception), with the native `volume key -> up/down` log firing.
  Full plan: `~/.claude/plans/please-plan-an-implementation-zany-shannon.md`.
* **Post-M7 polish.** Home screen also shows **HR/Cadence/Power** tiles (live BLE
  `sensorSnapshotProvider`, shown for the sensors the active bike has, "—" with no data). **Colour schemes**
  (`AppColorScheme` Dark/Light/B&W + Detailed/Detailed — Dark, Settings → Appearance): each
  restyles the app `ThemeData` (`buildAppTheme`), the offline map render theme (`dark.xml`/
  `light.xml`/`bw.xml`/`detailed.xml`/`detailed_dark.xml`, swapped via `activeMapModelProvider` reloading), and the overlay accents
  (`MapAccents`). The app theme + accents switch live; the **map render theme** applies on the
  next map (re)load (cold start, or as tiles redraw on pan) — already-rendered tiles stay in
  mapsforge's cache, and force-purging them (`MemoryTileCache.purgeAllCaches`) ANRs the main
  thread with a synchronous re-raster, so don't. **Direction arrows** on the recorded track +
  followed route: rotated
  `IconMarker(Icons.navigation)` glyphs (no image assets) oriented by `geo.bearingDegrees`,
  spaced adaptively (~60 max). Marker rotation only works via `IconMarker` (icon-font glyph) —
  the vendored `CaptionMarker`'s `rotation` arg is a no-op and the caption renderer ignores
  theta, so text can't be rotated.
  * The recorded track only accumulates **while recording** (cleared on start/stop). BLE
    sensors **auto-reconnect** on launch (`paired_sensors_store` + `SensorConnectionController`,
    read at startup from the home screen). CSC **cadence** holds through brief gaps (a 1 Hz
    notification with no new crank rev returns null → consumer keeps the last value; only drops
    to 0 after a few empty intervals) to stop the 0-flicker. Rides start/stop on the **TIME
    tile** (no button since 0.12.0, see M7). Recording keeps the screen on (wakelock enabled in
    `RecordingController.start`).
  * **Ride detail** (`track_detail_screen`) is **two tabs** — **Stats** and **Map** (the
    map above the elevation profile) — since 0.15.0 (0.14.0 had a third, Elevation tab).
    They used to sit in one scrolling page, where the page scroll, the map's drag and
    pinch-to-zoom fought each other even with `Listener`-based "isolated regions" (removed).
    **The `TabBarView` must keep `NeverScrollableScrollPhysics`** — swiping between tabs
    would steal the map's sideways pans (tabs change by tapping); the Map tab is kept alive
    (`_KeepAlive`), so going back doesn't reload the map.
    **Map and profile are linked** (`_MapTab`): one selected point index into a
    `RideProfile` (`core/metrics/ride_profile.dart`, pure + unit-tested: distance from the
    start per point, `indexAt(metres)`, `nearest(lat, lon, maxMeters)`, thinned
    `elevationSamples`). The profile (`RideElevationChart`, a fifth of the tab under the map
    since 0.15.1) is height over **distance**; a tap/drag on it selects the point at that
    distance — through a `Listener` that follows **only the first finger** (0.15.1): with a
    pan recogniser, a pinch made the selection alternate between the two fingers every frame
    on iOS ("two dots"; `ride_elevation_chart_test` replays it). fl_chart's own touch stays
    **disabled**, it would compete. The selection is a `CustomPaint` over the chart, which is
    built once per ride, so dragging doesn't redraw fl_chart. **The profile has the map's
    speed colours** (0.16.0): `RideSpeedTrack.of(points)` (`track_segments.dart`, pure +
    unit-tested — dedupe of repeated fixes, speed per point, `buildTrackRuns`) is the one
    source for both — `RideMap` draws its `runs`, the profile paints its `bands` as a
    hard-edged gradient over distance (`LineChartGradientArea.wholeChart` for the line, so
    stops are metres / chart width; the area's gradient spans first…last height). Change the
    colouring there, not in one view (the home screen's RIDE profile uses
    `profileSpeedBands`, beside it, since 0.23.0). The selection dot is white/black on both. A map tap
    (`model.tapStream`) selects the nearest track point within 30 px (`meterPerPixel` of the
    tap's projection), beside the track clears. On the map the selection is the in-place
    `LivePositionMarker` (moved every frame while dragging; a removed/re-added marker goes
    through the datastore's async init and lags), added last so it's on top; the map pans to
    it when it's off screen (`_reveal`). The ride map passes an empty `contextMenuBuilder`:
    mapsforge's default shows a "lat / lon" popup on every tap. Mapsforge's map pixels are
    screen pixels × `MapsforgeSettingsMgr().getDeviceScaleFactor()` — 1 in this app (never
    set), but `_reveal` and the fit divide by it anyway.
    The map (`RideMap`, `rideMapProvider`, an autoDispose mapsforge model) shows the track
    **coloured by speed** (red ≤10 → violet ≥60 km/h, `speed_color.dart`, segments merged by
    colour bucket) with a legend, a "show the whole ride" button and a **map-style button**.
    It opens fitted with `fitMapView` (`core/utils/geo.dart`): the largest *whole* zoom
    (mapsforge has no fractional zoom) at which the box fits, with **Mercator** latitude —
    the old fit treated degrees of latitude like longitude and rounded the zoom, cutting off
    north–south rides. **Ride map style** (`AppSettings.rideMapStyle`, null = the app's;
    `rideMapScheme`): its own render theme, from Settings → Appearance or the button on the
    map — tile caches are per view (`TileJobQueue`), so it never shows the home map's cached
    tiles. A new style is a new `MapModel`, and disposing the old one disposes its marker
    datastores, so `RideMap` makes a new datastore per model (`_markersOf`); new points
    (after "Clean GPS spikes") are redrawn in place. Stats include distance/time/avg/max + ascent + avg HR/cadence/power
    + **battery used** (`tracks.batteryStart/EndPercent`, schema v2; read via the native
    `cycle/battery` channel → `BatteryService` at recording start/stop; Android exposes whole-%
    only; iOS (`AppDelegate.swift`, `UIDevice.batteryLevel`) is rounded to **5 %** by iOS since
    iOS 17 — not fixable by the app — so short iOS rides read 0 %). The map **zoom is remembered** (`AppSettings.mapZoom`, saved on app pause, restored
    as the initial/first-fix zoom). The followed route renders as a dashed line of arrows
    (`RouteArrowsMarker`). The **live recorded track and the location dot are two
    long-lived custom markers** (`live_track_marker.dart`: `LiveTrackMarker` line +
    chevrons, `LivePositionMarker`) updated **in place** on each fix — never a
    `PolylineMarker`/`CircleMarker` removed and re-added per fix. mapsforge runs
    Douglas-Peucker (5 px) over a polyline's whole path whenever it's built
    (`WayProperties`), so rebuilding the track per fix re-drew already-drawn stretches
    slightly differently and could simplify a short out-and-back away; the remove/add also
    went through the datastore's async marker init (stale copies, late dot) and re-projected
    the whole ride every second. The track is append-only (projected once per zoom, cached
    `ui.Path` relative to its first point — absolute map pixels are too big for float32);
    chevrons sit every 90 m at zoom 16 (constant on-screen spacing), placed by distance
    from the start so they don't move as the ride grows. `_ScreenMarkerDatastore.topMarkers`
    paints track then dot last — the route/ghost markers are re-added on change and would
    otherwise cover them. Map **rotation is
    disabled** (vendored patch 2, `generic_gesture_detector` drops `RotationHandler`).
* **OruxMaps import** (Settings → Data → "Import from OruxMaps",
  `oruxmaps_import_screen.dart`). `lib/features/tracks/application/oruxmaps_import_service.dart`
  reads OruxMaps' `oruxmapstracks.db` (SQLite, `tracks`/`segments`/`trackpoints`; the
  position/time columns match the schema confirmed by github.com/wolfgangasdf/oruxtool, but
  heart rate/cadence/speed are packed into a `trkptsen` BLOB that reader doesn't document —
  see the sensor-decoding bullet below, and the file's doc comment) and merges its rides into
  Cycle's own database with the same "safe to run twice" start-time dedup as
  `BackupService.importBackup`. Distance/duration/avg/max are **recomputed** with
  `computeStatsFromPoints` rather than trusting OruxMaps' own segment stats. Entirely on-device,
  no PC/adb, via two paths:
  * **Bulk (recommended for a full ride history).** OruxMaps' database normally lives in its
    own private storage (`Android/data/com.orux.oruxmaps/…`), which Android 11+ blocks every
    other app — including file managers — from browsing (confirmed against a real device: the
    folder is simply inaccessible from a file-manager app). `lib/core/services/file_access_service.dart`
    checks/requests the **"All files access"** special permission (`MANAGE_EXTERNAL_STORAGE`;
    manifest + native `cycle/file_access` channel in `MainActivity.kt`, opens
    `Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION`) — the same permission a file-manager
    app holds, so once granted it lifts the block for Cycle too. This is a personal sideload, not
    Play-distributed, so Play's policy restricting who may hold this permission doesn't apply.
    Once granted, `OruxMapsImportService.findDatabaseOnDevice` locates `oruxmapstracks.db` itself
    (checks OruxMaps' known storage paths across every volume — same
    `getExternalStorageDirectories`-derived volume-root technique `MapStorageService` uses for
    maps — then falls back to a depth-bounded recursive search) and `importFromDeviceStorage`
    imports it directly; no manual file hunting needed. **OruxMaps ships as (at least) two
    separate Android package ids** — `com.orux.oruxmaps` (free) and `com.orux.oruxmapsDonate`
    (paid "Donate" version, same app) — each with its own storage folder; verified on a real
    device with the Donate variant installed (`_knownPackageIds` checks both).
  * **Manual pick, for when bulk still can't reach the file.** Some Android versions/OEM
    skins block `Android/data/<pkg>/…` from every app, including a granted one — confirmed
    on a real device where `File.exists()` returned false for the exact verified path even
    with "All files access" granted (`appops` showing `allow`), and Samsung's own file
    manager failed identically on the same folder with an explicit "only viewable from a
    computer" message. Since `file_picker` doesn't build here (AGP 9, see Known gotchas), a
    plugin-free SAF (`ACTION_OPEN_DOCUMENT`) picker is wired natively: `cycle/pick_document`
    in `MainActivity.kt` (`startActivityForResult`/`onActivityResult`, no plugin) →
    `lib/core/services/document_picker_service.dart` → a **"Pick database file"** button on
    the import screen. The screen's instructions tell users to copy `oruxmapstracks.db` out
    via a PC/USB connection (or any file manager that *can* browse it) into an ordinary
    folder like Downloads, then pick that copy. Both this and the share-intent path
    (`cycle/incoming_oruxmaps`) hand Dart a **path to a native cache-file copy, not raw
    bytes** — an early version returned the picked file's bytes as a single MethodChannel
    argument, which for an 80+ MB `oruxmapstracks.db` produced a **silently truncated**
    in-memory copy on a real device (the import "succeeded" but only covered the file's
    oldest rides, since it only got partway through before the transfer broke down);
    streaming straight to a cache file on the native side and handing back the path avoids
    marshalling the whole file through the channel at all.
  * **Import performance: one transaction per track, not one commit per point.**
    `OruxMapsImportService.importFrom`'s per-track/per-point insert loop originally awaited
    each `createTrack`/`addPoint`/`finalizeTrack` call individually, with **no transaction**
    wrapping them — every insert commits (fsyncs) on its own. A real multi-year OruxMaps
    history (hundreds of tracks, hundreds of thousands of points) made this take **well over
    an hour** on a real device, which looked indistinguishable from "the import silently
    stopped partway" if you checked before it finished (this is what actually produced the
    apparent "missing 2025/2026 rides" bug report — the import hadn't stopped, it just
    hadn't gotten there yet). Wrapping each **track's** inserts in one `_db.transaction()`
    (not one giant transaction for the whole import, so an interrupted run still keeps
    whatever it already finished) cut the same real-device import from 60+ minutes to
    ~3.5 minutes.
  * **Concurrent imports double-insert — guarded at both the UI and service layer.**
    `importFrom`'s dedup reads "already imported" once per call; two overlapping calls (e.g.
    a double-tap, or an impatient re-tap on the several-minutes-long import before it
    finishes) both see the same pre-import snapshot and neither sees the other's in-flight
    inserts, so every track in the overlap gets imported twice — confirmed on a real device
    (duplicate rows, same ride/start-time, after re-triggering the picker while a previous
    import was still running). `OruxMapsImportScreen` now shows a progress indicator and
    disables its import buttons while `_isImporting`; `OruxMapsImportService` itself also
    throws if a second `importFrom` is called while one is already in flight, as a backstop
    for any other caller. See "Remove duplicate rides" below for cleaning up duplicates a
    pre-fix import already left behind.
    Verified end-to-end on a real device (Galaxy A33) by simulating a user's manual-copy
    workflow: `adb`-pulling the on-device OruxMaps db (via its group-readable `.backup`
    file — the live db is owner-only 600, the rotating `.backup`/`.backup2` are 660, and
    even `adb shell`'s `cat` was blocked on the primary file by the same OS-level
    restriction as the app itself, though `ls` still listed it) to the host, `adb push`ing
    it back into `/sdcard/Download/` to stand in for a manual copy, then driving the actual
    picker UI (`am start` + `input tap`/`swipe`, bounds read via `uiautomator dump` —
    screenshot pixel coords need ×1.2 to map to real device coords, `uiautomator` bounds
    don't) through the system Files app to select it, and cross-checking the result via a
    fresh **Backup & restore → Export backup** pulled and inspected directly (`sqlite3`) —
    confirming the full 746/746 tracks (2023 through 2026) landed with zero duplicates
    after the fix, versus a silently-still-running partial import and later duplicate rows
    before it.
  * **Heart rate/cadence: packed into a `trkptsen` BLOB, not named columns.** A real device
    export's `trackpoints` table has no `heartrate`/`cadence`/`power` columns at all — an
    earlier version of this importer only looked for named columns (plus a doc comment
    claiming it read them "opportunistically", which was aspirational text that was never
    actually implemented) and so silently imported zero sensor data, even though the source
    had plenty. Reverse engineered against a real 746-track/420k-point export
    (`_decodeSensorBlob`): `trkptsen` is always exactly 16 bytes, four **big-endian
    float32s** `[heartRateBpm, cadenceRpm, temperatureCelsius, speedMps]`, `-1.0` as the "no
    data" sentinel (confirmed against real ranges: heart rate 56–181 with never exactly 0,
    cadence 0–~90 with genuine zeros while coasting) and thermodynamic absolute zero
    (-273.15°C) as temperature's sentinel (never populated in this export — no temperature
    sensor was ever paired). The blob's own speed is preferred over any named speed column
    too, since the real export had no separate speed column either (so speed was *also*
    silently never imported before this). Power isn't present in this blob at all — may
    simply not have been recorded for a rider with no power meter, unconfirmed either way.
    **Backfill for rides imported before this fix:** `importFrom` no longer just skips a
    track it's already seen — for an existing match (same start time) it now runs
    `_backfillSensorData`, filling in heart rate/cadence on that ride's already-saved points
    (matched 1:1 by position, existing non-null values left alone) via a new
    `AppDatabase.updatePointSensor`. So re-running "Pick database file" / "Import OruxMaps
    database now" after upgrading past this fix repairs already-imported rides too, not just
    new ones — `importFrom`'s return changed from a plain `int` to `({int imported, int
    backfilledRides})`, and `summarizeOruxImport` (shared by the import screen and the
    incoming-share auto-import) surfaces both counts, so a re-run that finds nothing new to
    import but fixes 746 existing rides doesn't read as "No new rides" with no other
    indication anything happened.
  * **Per-track GPX (no permission needed).** OruxMaps' own Track Manager can Export/Share a
    single ride as a `.gpx`, which — since OruxMaps owns that file — it can share directly
    regardless of the storage restriction above. `lib/features/tracks/application/gpx_ride_import_service.dart`
    (`GpxRideImportService.importRide`) imports a GPX's own timestamped track points as a past
    ride (same recompute + dedup as the bulk import). Because the existing `cycle/incoming_gpx`
    channel already treats every incoming GPX as a route to follow, `map_screen.dart`'s
    `_checkIncomingGpx` now checks `FollowRoute.isTimed` (a GPX with real per-point timestamps
    could be either): an untimed GPX still follows directly as before, but a timed one prompts
    "Follow route" vs. "Import as ride" before doing either.
* **Recalculate ride distances** (Settings → Data): a maintenance action —
  `recalculateAllTrackStats`/`recalculateTrackStats` (`track_repair.dart`) reruns
  `computeStatsFromPoints` over every finalised ride's already-recorded points and saves
  the result, without touching the points. For rides recorded before a change to
  `RideMetricsAccumulator`'s maths (e.g. the speed-integration distance fix above) so old
  rides read consistently with new ones — a one-tap, on-device fix, no adb/DB surgery needed.
* **Remove duplicate rides** (Settings → Data): `removeDuplicateTracks` (`track_repair.dart`)
  groups rides by exact start time and deletes every copy but the first-inserted (lowest id)
  one. Added alongside the OruxMaps import concurrency fix above, to clean up duplicates a
  pre-fix (or a future double-tapped) import already left behind — a one-tap, on-device fix,
  no adb/DB surgery needed. Safe to run any time; a no-op with no duplicates present.
* **Bike profiles** — record against different bicycles and view stats per bike or in
  total, without a pop-up on every ride. `BikeProfile` (`lib/core/models/bike_profile.dart`,
  `id`/`name`/`colorArgb`, colours from `kBikeProfileColors`) + `BikeProfilesState`
  (profiles list + `activeId`) persisted outside the SQL DB via
  `lib/core/services/bike_profiles/bike_profiles_store.dart` (`shared_preferences` JSON,
  same pattern as `SettingsStore`), managed by `BikeProfilesController`
  (`lib/features/settings/application/bike_profile_providers.dart`; a fresh install
  auto-seeds one default profile, "Bike 1", so there's always an active one — no setup
  dialog). `Tracks` gained a nullable `bikeProfileId` `TextColumn` (schema v3, plain
  `addColumn` migration, same shape as the v1→v2 one) — **not a SQL foreign key**, since
  profiles live in prefs, not the DB; a deleted profile just leaves old rides pointing at
  an id that matches nothing (same as a pre-feature ride with a null id).
  * **No pop-up, but still correctable:** `RecordingController.start()` stamps the new
    track with whichever profile is currently active — no prompt. Volume-up while **not**
    recording starts the ride as before; volume-up again *while already recording*
    (`HardwareButtonController`) calls `RecordingController.cycleBikeProfile()`, which
    advances to the next profile and **live-corrects the DB row** for the ride in progress
    (`AppDatabase.setTrackBikeProfile`) — so a wrong bike picked at the start can be fixed
    from the saddle without stopping. `setBikeProfile`/`cycleBikeProfile` are the single
    path both the hardware-button cycling and the on-screen picker go through.
  * **Display + manual pick:** a coloured chip (`_BikeProfileChip` in `map_screen.dart`)
    shows the active profile's colour + name. It sits in the **AppBar's `leading` slot**
    (a fixed-width reservation), not the title — an earlier attempt put it in the title
    `Row` alongside "Cycle" and it overflowed once the 5 action icons + title + chip all
    competed for the same narrow app-bar width (only caught by an emulator screenshot;
    plain `flutter analyze`/tests don't render real widths). Tapping the chip opens a
    bottom sheet to explicitly pick a profile (works without hardware buttons too, e.g.
    iOS) or jump to **Settings → Bikes → Bike profiles** (`/bike-profiles`,
    `BikeProfilesScreen`) to add/rename/recolour/delete profiles and set the active one.
  * **Per-bike settings** (`BikeSettings`, `lib/core/models/bike_settings.dart`): wheel
    circumference, auto-pause on/off + speed, auto-start on/off + speed (fixed 8 km/h
    until 0.8.0; the dialog takes 2-40 km/h — walking pace is deliberate, the rider uses a
    profile for hiking too; below 2, GPS drift while standing could start a ride) — everything that belongs to a
    bike rather than the rider/phone — live on `BikeProfile.settings` (+ `settingsClock`),
    edited on `BikeSettingsScreen` (`/bike-profiles/:id`: also the bike's sensor choice,
    `showBikeSensorPicker`), reached from Settings → Bikes → "Settings for <active bike>"
    or the bike row's menu. They were app-wide `AppSettings` fields until 0.7.x.
    **Resolve through `bikeSettingsFor`, never read `BikeProfile.settings` directly:**
    `null` = never set for this bike (upgraded install, or synced from an older phone) →
    the phone's former app-wide values (`AppSettings.legacyBikeSettings`, read from and
    written back under the old prefs keys, never editable) → defaults. Deliberately *not*
    migrated with an epoch-0 clock like `_adoptLegacy`: two phones' different legacy values
    would then tie and one phone's would silently win; with the fallback each phone keeps
    what it had until the rider edits the bike. A ride with no bike (imports) or a deleted
    one gets the active bike's. Consumers: `activeBikeSettingsProvider` (wheel, through
    `activeBikeSetupProvider` so a wheel set's own size wins (0.31.0) →
    `sensorSettingsSyncProvider`, listened from `main()` → `SensorService.setWheelCircumference`,
    which also updates already-linked `CscCalculator`s; auto-pause → `RideController`,
    read **per fix**, so a mid-ride bike switch applies from the next one; auto-start →
    `AutoStartController`, which subscribes only while the active bike has it on but reads
    the speed and on/off per fix, so a bike switched in Settings can't start a ride its
    own setting forbids) and
    `bikeSettingsLookupProvider` (stats recompute per ride's bike: recover, resume,
    recalculate, clean spikes). A new bike copies the active bike's settings. They sync as
    their own part (`ProfilesDoc._settingsKey`), like the sensor choice.
  * **Per-bike sensor selection:** each profile's ⋮ menu has "Sensors for this bike" — a
    checklist (sourced from `sensorConnectionProvider`'s full paired-sensor list) that sets
    `BikeProfile.sensorIds` (`null` = all paired sensors, the default). Only sensors checked
    for the *active* bike are actively pursued (see the BLE sensors reconnection note above)
    and shown as dashboard tiles — so a second bike with no cadence/speed sensor doesn't
    endlessly retry connecting ones that live on a different bike, and doesn't show empty
    tiles for them either. Pairing a new sensor from the Sensors screen adds it to the active
    profile's selection too (if that profile has a restrictive one), so it isn't immediately
    dropped as out-of-scope.
  * **Rides list filtering:** `TracksScreen` gets an "All" + per-bike `ChoiceChip` row
    (`selectedBikeProfileFilterProvider`, a plain in-memory `Notifier`, not persisted —
    only shown once you have 2+ profiles, since one bike has nothing to filter), which
    filters both the ride rows and the existing week/month/year summary cards
    (`computeRideSummaries` already takes a plain `List<Track>`, so filtering before
    calling it gives per-bike or total summaries for free) — plus a small colour dot per
    row (also only shown with 2+ profiles, since a single bike's colour carries no
    distinguishing information).
  * **Correcting past rides:** the picker bottom sheet is shared
    (`lib/features/settings/presentation/widgets/bike_profile_picker.dart`,
    `showBikeProfilePicker`) between the home-screen chip and a "Bike" row on
    `track_detail_screen.dart` (shows the ride's current bike, or "Unassigned"; tap
    to change — writes straight to `AppDatabase.setTrackBikeProfile` and invalidates
    `trackProvider`/`tracksProvider`, since this is a past/finalised ride, not the
    live one `RecordingController` owns). For fixing a whole history at once (e.g.
    after renaming the auto-seeded "Bike 1" to your actual bike), each profile's
    menu on `BikeProfilesScreen` has **"Assign all rides to this bike"** —
    `AppDatabase.assignAllTracksToBikeProfile` (`update(tracks)` with no `where`)
    unconditionally overwrites every ride's bike, behind a confirm dialog that
    states the ride count.
  * **Classify rides** (`RideClassifierScreen`, `/classify-rides`, reached via the
    filter icon on `TracksScreen` — the Rides/trip-history list, not Settings) —
    finds old rides matching a combination
    of criteria and bulk-assigns just the matches to a bike, for classifying a
    ride history recorded before profiles existed. `RideClassifierFilter` +
    `filterTracksForClassification` (`lib/features/tracks/application/
    ride_classifier.dart`) split the work in two: cheap criteria that live
    directly on `Tracks` (only-unassigned, distance/avg-speed/max-speed/date
    range) run as SQL via `AppDatabase.tracksMatching`; criteria that only exist
    on `TrackPoints` (has cadence/heart-rate/power data) then narrow that result
    by loading points **only for the already-filtered candidates** — not the whole
    ride history — checking `points.any((p) => p.<field> != null)`. Matches are
    bulk-assigned via `AppDatabase.assignTracksToBikeProfile(ids, bikeProfileId)`
    (distinct from `assignAllTracksToBikeProfile` — this one takes a specific id
    list rather than unconditionally touching every ride).
    **"Had a speed sensor" is deliberately not offered** as a criterion: unlike
    cadence/HR/power, the recorded `speedMps` never distinguished GPS from a BLE
    sensor — only the resulting number was stored, not its source — so it can't be
    reconstructed for rides recorded before this shipped. `TrackPoints` gained a
    nullable `speedFromSensor` `BoolColumn` (schema v4, plain `addColumn`
    migration) fed from `RideController`'s already-computed `_fusion.isUsingBle`
    through `RecordingController.recordPoint`, so **new** rides going forward can
    be classified by it; old points stay `null` (unknown, not "false").

* **Home screen layout + elevation** (0.9.0). The map's tiles come from the active bike's
  `HomeLayout` (`lib/core/models/home_layout.dart`, in `BikeSettings.homeLayout`, so it is
  per bike and syncs with the bike settings; stored only once it differs from
  `HomeLayout.standard`, which is the pre-0.9 screen): rows of up to 3 `HomeTile`s at the
  top and bottom, an elevation profile alone in its row. All edits are pure functions on
  the layout (swap, move to a row's end, move to a new row, add, replace, remove;
  unit-tested). `HomeOverlay` (`features/map/presentation/home_overlay.dart`) draws it and
  is the editor: long-press a tile → `homeLayoutEditingProvider` (the app bar becomes
  "Layout for <bike> · Done", back finishes); drag onto a tile = swap, onto a row's "+" =
  move there, onto a "+ row" line = own row, onto the bin = remove; tap = picker
  (`showHomeTilePicker`). Each tile (`HomeTileView`) watches only its own value, so the
  map screen no longer rebuilds per fix — it keeps `rideMetricsProvider` alive with a
  `ref.listen` (the recorded points' sensor values depend on it, whatever tiles show).
  Sensor tiles hide for sensors the bike doesn't have, the route profile while no route is
  followed (all show while editing); a row keeps each tile at its full-row width, centred.
  Bike settings → Home screen: "Edit" (active bike: goes home, editing) and "Reset".
  **Elevation** (`lib/core/metrics/elevation.dart`, pure + unit-tested): `RideElevation`
  in `RideController` smooths the GPS height (5-fix average), counts climb with a 5 m
  hysteresis (a rise counts in full once 5 m above the last low) and only from fixes at
  ≥0.3 m/s (standing still, the height wanders by metres), and builds the ride's
  `ElevationProfile` (height over ride distance, ≤400 points). `rideClimbMeters` counts a
  saved ride's points the same way (the saved speed is the same fused one), so the ride
  details' Ascent equals the live CLIMB; `computeStatsFromPoints` rebuilds it on resume.
  ELEV shows the smoothed height whether or not a ride records. A route's heights come
  from the GPX `<ele>` (`RoutePoint.elevationMeters`; the fingerprint ignores them):
  `FollowRoute.elevationProfile`, `totalClimbMeters`, `climbRemainingMeters(traveled)`
  (2 m hysteresis — terrain-model heights aren't jittery). The strips are
  `ElevationProfileStrip` (a `CustomPainter`, a 20 m minimum height range so a flat ride
  doesn't look mountainous). `integration_test/home_layout_test.dart` edits the layout on
  the real home screen and rides a hill.
* **Start/stop places, keep screen on, continue a stopped ride** (0.10.0; prompted by
  accidental stops from the iOS hand-over-screen hold). All three in Settings → Controls.
  * **Places** (`RidePlace`, `lib/core/models/ride_place.dart`; `/places`,
    `RidePlacesScreen`; prefs JSON via `RidePlacesStore`, **local, not synced**; master
    switch `AppSettings.placesEnabled`). A point + radius (25-200 m), `PlaceTrigger`
    start / stop / both, added at the current fix (≤20 m accuracy). Rule
    (`PlaceTriggerDetector`, `lib/core/controls/`, pure + unit-tested): a ride **starts on
    leaving** a start place and **stops after staying 20 s at** a stop place
    (`placeStopAfterProvider`; a wall-clock timer, so a garage that loses the GPS still
    stops it; riding past doesn't). Both are *transitions*: inside must have been seen
    before leaving counts, and outside (during the ride) before arriving counts — a ride
    started by hand inside a stop place isn't stopped there. **Pass through**
    (`RidePlace.passThrough`, 0.11.0, only offered for stop/both places): a point on the way
    (end of the street, a crossing) stops the ride **on leaving**, without the stay, if the
    rider got into it during this ride (`_enteredRiding`, cleared whenever not recording —
    so a ride started inside isn't stopped on the way out); staying there stops nothing.
    Starting is on leaving for every place, however the rider got in (passing through
    included), so the option changes nothing for starts — the same exit that stops a ride
    never starts one (`recording` is per fix). Defined that way by the user: start and
    pass-through stop on leaving, an ordinary stop on entering.
    **No place stops a ride in its first 10 minutes** (0.12.2, `stopGrace` /
    `placeStopGraceProvider`, counted per detector from the first fix seen recording, so
    from a start *or* a continuation): two real stops a few minutes into a ride, on the way
    out — a pass-through point, and a 200 m stop place (up to 400 m across, over a minute
    at 20 km/h, so the 20 s stay ran out while riding through it). Leaving a pass-through
    place in that time stops nothing; a stay that would end in it is stretched to its end
    (the timer is `max(stopAfter, grace left)`), so arriving somewhere close and staying
    still stops the ride. Only `isAccurateEnough` fixes;
    outside = beyond radius + 20 m (edge band changes nothing). `PlaceTriggerController`
    (watched by the home screen like auto-start, places/setting read per fix) calls the
    ordinary `start()`/`stop()` and posts a `RideNotice` (home-screen snackbar). Leaving
    needs the GPS, i.e. the app in the foreground — hence the next setting.
  * **Keep screen on without a ride** (`AppSettings.keepScreenOnMinutes`, 0 = off default,
    5-60): `KeepScreenOnController` (`keep_screen_on_providers.dart`, listened from `main()`)
    holds wakelock owner `ownerKeepOn` while the app is open, released once the phone hasn't
    moved (accurate fix > 50 m from the last move) for that long, re-held on a move, a ride
    stop and app resume. The timeout is the point: otherwise a phone left on a desk keeps
    screen **and GPS** (held while foreground) on until the battery is empty.
  * **Continue a stopped ride** (`AppSettings.continueRideWithinMinutes`, default 30, 0 =
    off). `start({manual: true})` — a tap on TIME (`toggle`), volume-up, the
    proximity hold; **not** auto-start or places, and plain `start()` defaults to
    `manual: false` — continues the ride stopped last (`SyncMeta` `last_stopped_ride`, so
    only a ride stopped on *this* phone, never a synced one) if `shouldContinueRide`
    (`ride_continuation.dart`, pure): stopped ≤ window ago and a **current** fix (≤30 s old,
    ≤50 m accuracy — iOS hands out a cached position first) within 200 m of its last point.
    Without a current fix it waits up to `continueFixWaitProvider` (15 s; `_starting` guards
    a second start meanwhile), then starts a new ride. A continuation reuses `resume()`'s
    path, which now **reopens** the track (`AppDatabase.reopenTrack`, `endedAt = null`, no
    clock) so it's unfinished while recording (crash recovery + sync guard above). Its
    notice offers **NEW RIDE** (`startNewRideInstead`: drops the points since, restores the
    old row from the snapshot, starts a new ride). The continuation check must never break
    a start: any error there means a new ride.
  * **Apple Health waits until a ride can't be continued** (`settleStoppedRide`): at stop it
    schedules the save for the end of the window; a new ride's start saves the previous one
    at once (`force`); `stoppedRideSettlerProvider` (from `main()`) re-checks at launch and on
    every app resume, since iOS suspends the app and its timer. `saveIfEnabled` returns false
    on a failed save, which keeps the meta for a retry. Reason: a workout can't be extended
    later and Strava imports it right away, so saving at the stop would split a continued ride.
  * Tests: unit (`place_trigger_detector_test`, `place_trigger_controller_test`,
    `ride_continuation_test`, `keep_screen_on_test`, continuation group in
    `recording_controller_test`, deferred saves in `apple_health_test`, the sync guard in
    `sync_service_test` — mutation-checked), widget (`ride_places_screen_test`,
    `settings_screen_test`), GUI `integration_test/ride_places_test.dart` (set up in
    Settings, leave → start, return → stop, manual start → continue, NEW RIDE). **Not yet
    verified on a real phone** — check there: a start on leaving home with the screen kept
    on, the stop on arrival with the screen off (A33 `dumpsys location` still one continuous
    request), and the iOS deferred Apple Health save.
* **Battery runtime test** (`lib/features/battery_test/`, Settings → Data, `/battery-test`):
  answers "how long does the phone last on a ride" without riding. While running, the app's
  `locationServiceProvider` returns a `SimulatedRideLocationService`: a `SimulatedZigzag`
  (`lib/core/battery_test/simulated_zigzag.dart`, 1 fix/s, speed varying 25-35 km/h as two
  overlapping sine waves with an exact integral for the distance), a lawn-mower pattern of
  3 km east/west rows 300 m apart advancing north, starting at the last real fix (else the shown
  map's centre) and kept inside the shown map's bounds (`installedMapBoundsProvider`, minus
  200 m; ±20 km when unknown, ~1 km for the demo map), turning back onto rows *between* the
  earlier ones (van der Corput offsets). **Why not a loop** (the first version was an 800 m
  circle): a loop re-draws the same cached tiles lap after lap, while a ride keeps rendering
  fresh map, so the loop overstated the runtime; 450 km (15 h at 30 km/h) of zigzag still spans only
  ~40 km, so it stays on a regional map. **DIST/AVG/MAX run during a test**
  (`RideController._accumulating` = recording OR `simulatedRideProvider != null`; reset by the
  test's start/stop), but `recordPoint` still only runs for a real recording. Like a ride, the test also **draws the track**
  (`map_screen` grows `_path` while `batteryTestProvider != null`, cleared when a test starts or
  ends) and **writes every fix to a database** — a throwaway `AppDatabase` on
  `battery_tests/scratch_ride.sqlite` (`BatteryTestStore.openScratchDb`), same schema and
  insert path as `recordPoint`, deleted on stop and before the next test. Both are real per-fix
  costs of a ride; leaving them out (as the first version did) also overstated the runtime. A
  track is one `PolylineMarker` whose whole path is re-projected on every fix (the library only
  culls by the *whole* track's bbox), so its cost grows with point count, not visible length.
  The **real GPS stays
  subscribed underneath** (`deviceLocationServiceProvider`; fixes are only counted) and the
  screen is held on (`ScreenWakeService.ownerBatteryTest`). The platform GPS is now
  `deviceLocationServiceProvider`; `locationServiceProvider` is the effective one everything
  reads, and tests keep overriding that. `locationPowerControlProvider` unwraps the simulation
  to reach the real service's gate. **`RecordingController.start()` refuses while a test runs**
  (`simulatedRideProvider != null`), so simulated positions can never become a ride (volume
  keys, auto-start and the TIME tile all go through it). Results are **not in the ride DB**
  (deliberately, which also avoids a schema bump): one JSON-lines file per test in
  `<appSupport>/battery_tests/` (`BatteryTestLog`), appended with a flush every minute, so it
  survives the phone dying. No `stop` line means the phone switched off, and the last sample is
  the time of death (±1 sample). The map screen announces an unseen shutdown result once
  (`unseenShutdownResultProvider`, then a `seen` line). On iOS the levels are 5 % steps, so the
  **runtime** is the reliable number and %/h is only shown from 10 min on.

* **Chains** (0.13.0; `lib/features/chains/`, `lib/core/models/chain_log.dart`,
  `lib/core/metrics/chain_distance.dart` + `chain_wax_stats.dart`, all pure + unit-tested).
  Per bike: chains (name, `type`, `startMeters` ridden before, `remindAfterMeters`, `used`)
  and a log of `ChainEvent`s — `waxed` (with an optional free-text `wax`) or `mounted` (put
  on the bike) — each with a time the rider can correct. `/bike-profiles/:id/chains`
  (`ChainsScreen`; tiles in Settings → Bikes and at the end of the bike's settings) and
  `/chain-stats?bike=` (`ChainStatsScreen`).
  * **Stored in prefs** (`bike.chains`, `SharedPrefsChainLogStore`, next to the bike
    profiles — not the ride DB, no schema bump), synced with the profiles (see sync above).
    Every chain and every entry is one record, newest `clock` wins as a whole (a removal
    beats a same-clock live copy); deletions are markers. `ChainLogController._stamp` is
    strictly increasing so two quick edits never tie.
  * **Distances are derived, never stored.** `attributeRides`: a ride counts for the chain
    of its bike (resolved through aliases) **put on last before the ride started**; rides
    with no bike or before any chain count for none; only finished, non-trashed rides
    (`chainRidesOf`). Total = `startMeters` + those rides; "since waxing" = those after the
    chain's last waxing (never waxed: all of them). So a recalculated, reassigned, deleted
    or synced ride counts at once — don't add per-ride counters. **A deleted chain keeps the
    bike for the time it was on** (its mount events stay in the timeline), otherwise its
    rides would move to the chain before it; deleting a wrong *mount entry* is how a wrong
    swap is undone.
  * **Wax stats** (`waxStints`): each waxing's distance = the chain's rides after it and up
    to its next waxing (the last one runs on). `WaxSummary.avgMetersPerWaxing` averages
    only *finished* waxings that were ridden (a redo before riding isn't one). Grouped by
    wax / chain type ignoring case (`ChainLog.waxKey`), named as spelled last. **Used
    chains** (`Chain.used`: ridden before, e.g. oiled) keep their distance and reminder but
    are left out of every sum and average on the stats screen.
  * **Reminder:** `RecordingController.stop()` → after finalising, unawaited
    `remindChainCheckAfterRide` (never throws) → `dueChainCheck` for the ride's bike's
    chain on the bike → a `RideNotice(reminder: true, actionRoute: …/chains)`. The home
    screen shows notices through `RideNoticePresenter`
    (`lib/features/dashboard/presentation/`): a reminder queues behind a notice showing,
    and one posted after it (a place's "Ride stopped" comes right after the stop) doesn't
    drop it — it shows again afterwards. **Flutter 3.44 snackbars with an action persist**
    (`SnackBar.persist` defaults to `action != null`); the reminder relies on that on
    purpose and is dropped when the next ride starts (`dismissReminder`, from the map
    screen's `recordingProvider` listener) so it never covers the stats while riding. The
    "NEW RIDE" notice persists too, since it has an action.
  * **CHAIN home tile** (0.17.0, `HomeTile.chain`): since waxing big (with a drop), "Σ"
    total small on the label line (`MapStat.detail`), red once due; a tap opens
    `/bike-profiles/<active>/chains` (`map_screen` `onTileTap`). Its value is
    `activeChainTileProvider`: the active bike's chain stats **plus the ride being recorded**
    (`rideMetricsProvider.distanceMeters` while `recordingProvider`) — the rides list only
    has a ride once it's finished (`chainRidesOf`), so without that the tile would stand still
    all ride. A battery test's simulated distance doesn't count (not recording).
  * **Swapping is one tap** (0.17.0): "Put on bike" logs `mounted` at now with an Undo
    snackbar (no date dialog; an earlier swap is corrected from its log entry). Undo
    snackbars here set `persist: false` — with an action, Flutter 3.44 keeps a snackbar until
    dismissed.
  * Tests: unit (`chain_log_test`, `chain_distance_test`, `chain_wax_stats_test`,
    `chain_log_controller_test` incl. the reminder after a stop, `chain_tile_test`, a
    multi-phone case in `sync_service_test` — mutation-checked), widget
    (`chains_screen_test`, `chain_stats_screen_test`, `ride_notice_presenter_test`, the
    CHAIN group in `home_overlay_test`), GUI `integration_test/chains_test.dart` (add a chain
    in Settings, wax it, ride with the CHAIN tile counting along and turning red, the
    reminder on stop opens the chains and the stats, the tile opens the chains).

* **Wheel sets** (0.31.0; `lib/core/models/wheel_log.dart`, `bike_setup.dart`,
  `lib/core/metrics/wheel_sets.dart`, all pure + unit-tested; `lib/features/wheels/`). Asked
  for to switch the Fokus between summer wheels and winter wheels with spikes. Built like the
  chains: per bike, `WheelSet`s (name, `tyre`, `circumferenceMeters`, `extraWeightKg`; a
  null value = the bike's own) and `WheelEvent`s ("put on at"), each one record with a clock
  (newest wins, removal markers), in prefs (`bike.wheels`, `SharedPrefsWheelLogStore`), synced
  inside the profiles file.
  * **`BikeSetup`** = a bike's own `BikeSettings` + the set on it: `tyre` (set's → bike's →
    the kind's typical), `crr`, `cdaM2` (the kind's), `bikeWeightKg` (+ the set's extra),
    `wheelCircumferenceMeters` (set's → bike's). **Everything that uses tyres, weight or
    wheel size reads a `BikeSetup`**: the live estimate and the speed sensor
    `activeBikeSetupProvider` (from `activeBikeSettingsProvider` + the set on the active bike
    now), the power sheet, the ride card `bikeSetupLookupProvider(bikeId, at:)`. **Never fold
    the set into `activeBikeSettingsProvider`**: `saveHomeLayout` saves
    `activeBikeSettingsProvider.copyWith(homeLayout: …)` back as the bike's settings, which
    would write the set's values into the bike.
  * **Which set** (`wheelSetAt`): the set of that bike put on last at or before the time, a
    deleted set too (it keeps the time it was on, so its rides keep its tyres); none before
    the bike's first switch = the bike's own. A ride counts by its **end**, not its start (a
    switch logged a minute into a ride that started by itself still counts for it) — unlike
    the chains, which count by the start. Distances (`computeWheelStats`, `wheelStatsProvider`)
    are derived from the rides list, never stored.
  * **UI:** `/bike-profiles/:id/wheels` (`WheelsScreen`, the bike settings' "Wheels" section):
    sets with their values and distance, "Put on" (now, Undo snackbar — `putWheelsOn`, shared),
    add/edit dialog (empty fields = the bike's; the first set is put on unless unticked), the
    switches with editable dates (`pickWhen`, the chains' date/time dialog). The bike settings'
    Tyres / Wheel circumference rows show the set's value while it has one, and open the wheel
    sets. **Quick switch:** the home screen's bike chip sheet lists the active bike's sets
    (`showBikeProfilePicker(wheelSets:, onWheels:)`; the ride-detail picker passes none).
  * Tests: unit (`wheel_log_test`, `wheel_sets_test` incl. `BikeSetup`,
    `wheel_log_controller_test` incl. the providers, a wheel set in `live_power_test`, the
    sensor's wheel size in `hardware_button_controller_test`, `profile_sync_test`, a
    two-phone case in `sync_service_test`; 19 mutations caught), widget
    (`wheels_screen_test` incl. the bike settings and the chip sheet, the ride card on the
    wheels of its end in `ride_power_card_test`, `power_info_sheet_test`), GUI
    `integration_test/wheels_test.dart` (two sets made in the bike settings, the sensor's wheel
    size and POWER following them, the switch from the bike chip mid-ride, the ride counted
    for the set it ended on). Not yet seen on a phone.

* **Rain radar overlay** (0.18.0; `lib/core/radar/` pure + unit-tested,
  `lib/features/radar/`). Switched on from the app bar's **layers menu** (`_MapLayersMenu`:
  "Rain radar" + "Manage maps…" — the layers icon used to open Manage maps directly; it's
  filled while the radar is on) or Settings → Appearance (`AppSettings.radarOverlay`, off by
  default). Home map only.
  * **Source: DWD's composite first, OPERA beyond it** (0.32.0; `DwdRadarSource`,
    `radar_grid.dart`). The rider compared again (14 Dec 2026 ~21:00 UTC: DWD's map light
    rain, the app none, for 20 min). Not timing, smoothing or projection — OPERA's data:
    against DWD's 10-min rain gauges (90 stations in southern Bavaria, opendata.dwd.de
    "now"), the stations whose wet/dry agreed were DWD's WMS 75/78 (21:00/21:15), OPERA RATE
    raw 57/69, as the app drew it 63/70, **DWD's data through the app's own drawing 74/78**
    (`.cache/compare/radar/`; OPERA had rain in the Alpine valleys — Krün, Kreuth,
    Lenggries, Garmisch — and missed Inzell, Samerberg, Bad Feilnbach). Overlap (IoU) OPERA vs
    DWD peaked at zero time shift (~0.75). **The API** (GeoServer): newest time = WMS 1.1.1
    `GetFeatureInfo` on `dwd:Niederschlagsradar` at a **fixed point** (51.0 N 10.5 E, never the
    rider's), its `REFERENCE_TIME` (the newest analysis, 3-10 min old; the layer's default
    `TIME` is a **forecast** frame — the product runs to +2 h, the planned nowcast); tiles =
    WCS 2.0.1 `GetCoverage` of `dwd__Niederschlagsradar` (= `Radar_rv_product_1x1km_ger`,
    field RV_ANALYSIS) with `subset=Lat(s,n)`, `Long(w,e)`, `time("ISO")`,
    **`REFERENCE_TIME("ISO")`** (the analysis; see the forecast below),
    `geotiff:compression=Deflate`, below level 0 `scaleSize=i(W),j(H)`. The answer is a
    big-endian tiled Deflate float32 GeoTIFF, georeferenced by ModelTransformation (34264),
    EPSG 4326, on the server's own grid (~0.0129° × 0.0087°, the box widened ~3 % each side),
    so `readGeographicTiff` (`cloud_geotiff.dart`) reads it and `packTile` takes each tile
    pixel's centre from it. **Values: mm per 5 min** (×12 = mm/h, checked against the WMS
    class edges); 0 or -0.001 = nothing detected, **-999 = no coverage** (Vienna, Graz,
    Klagenfurt, Bozen, Lienz), 4294967296 = the GeoTIFF's no-data beyond the composite.
    `DwdRadarSource.grid` is our own `LatLonGrid` (1.47 E / 56.21 N, 0.013° × 0.009° ≈ 1 km,
    1326 × 1167, 256 px tiles ≈ 280 × 250 km, 4 levels to one 166 × 146 tile). Requests are
    usually 0.2-0.3 s; transient HTTP 500s and TLS handshake failures happen (→
    `RadarUnreachable`, tiles retried after 30 s). A Munich tile in rain ~60 KB, a dry one
    ~1.5 KB. `RadarProvider` (`radar_frame.dart`) carries each source's timing: DWD every
    5 min, out after 4 (next check at frame + 9), a minute between "not yet" checks, kept
    30 min, amber after 20 (on 15 Dec 2026 frames came 10 min late, so a frame was 15 min old
    just before the next), ≤ 6 tiles, **not** read as snow (`snowAsRain` false: RV is DWD's
    map's own value, snow included; the stars still show), smoothed **4 pixels each way at
    level 0** (σ 1.4 km, the look the rider chose on 1 km DBZH), 2 at coarser levels; OPERA
    as below. **Two layers in one picture** (`RadarRasterJob.layers`, `RadarRasterLayer`):
    each place comes from the first layer that covers it — outside its grid or mostly no
    coverage → the next; a first-layer tile still loading draws **nothing**, not OPERA's
    picture; grey only where every layer is exhausted and one said no coverage.
    `RadarRaster.beyondFirst`/`layersUsed` go back to the controller (`coverage(beyondPrimary:,
    primaryDrawn:)`), which fetches OPERA (`radarFallbackSourceProvider`, its own `_Feed`)
    **only while the picture reaches beyond DWD's coverage, or DWD has no picture**
    (offline/unavailable), and drops it again otherwise. `RadarState.frame` = DWD's,
    `.fallback` = OPERA's (only while needed), `.drawn` = those whose pictures are on the map
    (the credit's and the time's — over Monaco only OPERA's). Drawing cost with DWD's 9 taps
    (JIT, rain over half the area, 468 × 1024): 48-76 ms at zoom 9-15.
  * **Beyond DWD: OPERA RATE** (surface rain rate in mm/h, 2 km, a frame every 15 min, out
    **12 min** after its time — on 14 Dec 2026 every one to the second — kept 24 h) from
    `https://s3.r1.cloud.eumetsat.int/openradar-24h/`, file name from the clock
    (`OPERA@YYYYMMDDTHHMM@0@RATE.tiff`, `OperaRadarSource.pathOf`), no listing call (the
    bucket does list, `?list-type=2&prefix=…`, handy for checking delays).
    **Not DBZH** (maximum reflectivity, 1 km, every 5 min, out after 4), which 0.18-0.29.0
    drew: it's the strongest echo anywhere in the column, so in winter it shows
    precipitation aloft that never reaches the ground (and the melting layer's bright
    band). The rider saw "the radar looks different on DWD (shifted?)": on 14 Dec 2026 05:15
    UTC DBZH had rain over all of Munich, while DWD's WMS and RATE — matching each other
    town by town — had Munich dry and the rain 15-20 km south (Garmisch → Kufstein). Not a
    shift: the projection was right. RATE's metadata says `zr_a` 200 / `zr_b` 1.6, i.e.
    Marshall-Palmer like the colour classes, so `radarLevelsOfRate` packs mm/h back into
    the reflectivity levels the drawing and the snow conversion work in. Chosen because the rider is in **Germany and Austria**: DWD's WMS
    (`dwd:Niederschlagsradar`, easy server-rendered tiles, even a +2 h nowcast) returns
    no-data (-999 via GetFeatureInfo) for Graz, Vienna, Klagenfurt and Bozen; RainViewer's
    free tier stops at zoom 7, has no nowcast since 2026 and is personal/educational only;
    GeoSphere Austria publishes only NetCDF4/HDF5 grids (~0.8 MB a step, slow). OPERA has
    no Austrian or Italian radars in its node list, but neighbours cover Vienna; whether
    rain in Carinthia's valleys shows is the radars' limit, not the app's. The bucket
    answers **403** (not 404) for a frame not out yet. If EUMETNET moves it again, the
    backup is `https://object-store.os-api.cci1.ecmwf.int/openradar-24h-backup`.
  * **Only the needed bytes**: the file is a cloud-optimised GeoTIFF (1900 × 2200 at 2 km,
    512 px Deflate tiles, two float32 samples per pixel — RATE + quality — overviews at
    4-16 km; DBZH was 3800 × 4400 at 1 km).
    `parseCloudGeoTiff` (our own minimal reader: classic TIFF, chunky float32, Deflate, LAEA
    GeoKeys — anything else is a `FormatException`, so a format change shows "no radar",
    not a wrong picture) reads the header from one 16 KB range request; `radarTilesFor`
    picks the coarsest level whose pixels cover ≤ 2 screen pixels (≤ 4 tiles, else
    coarser) and only those tiles are range-fetched. Samples are packed to a byte
    (`radarLevelsOfRate`: NaN or 0 mm/h = covered/no echo → 0, fill -9999000 = no coverage
    → 255, else the rate's Marshall-Palmer reflectivity in 0.5 dBZ steps, ~7 % in mm/h).
    Drawn from 0.1 mm/h (7 dBZ); no coverage is a faint grey.
  * **The look: like the DWD app** (0.19.2, chosen by the rider from renders of the same
    frame beside a WarnWetter screenshot). Colours are DWD's radar-map classes
    (`kRadarClasses`, the `dwd:Niederschlagsradar` SLD on maps.dwd.de: 15 classes
    0.1-150 mm/h, `intervals`, so flat colours with sharp edges; dBZ ↔ mm/h by
    Marshall-Palmer Z = 200 R^1.6, `radarDbzOfRate`/`radarRateOfDbz`), all at `kRadarAlpha`
    (65 %). **The app's map is smoothed** (the WMS draws crisp 1 km squares when zoomed in,
    the app doesn't): broad bands, no 1 km detail. `rasterizeRadar` therefore averages the
    radar pixels' **rain rates** (no echo = 0) with a binomial kernel **2 pixels each way**
    (1 4 6 4 1, σ = 1 radar px = 2 km; on 1 km DBZH it was 4 each way, 1 8 28 56 70 56 28 8
    1, σ 1.4 km — kept on 2 km pixels it blurred bands into blobs and averaged a 6 km
    shower's core two classes down), **over covered pixels only** (weights summed
    alongside — rain neither fades at the coverage's edge nor spills into a tile that isn't
    loaded), then a **cubic B-spline** over the 4 × 4 around each picture pixel. In mm/h,
    not dBZ: light rain's band at the edge is a few km wide, as on DWD's map. The averaged
    value also exists a few pixels past the coverage, so the B-spline runs up to the edge
    without a seam (the prototype switched to a straight blend at the coverage edge and
    drew steps). History: 0.18 took the pixel under each picture pixel (squares); 0.19.1
    blended bilinearly in dBZ with a continuous colour scale — "smoothed but chunky" and
    blurred; classes over a Catmull-Rom field (no averaging) still drew every 1 km pixel
    as a blob — "neither smoothed nor cubic, like the DWD app". **Snow reads 1-2 classes
    heavier than in the DWD app** (in the comparison, snow over Holzkirchen: yellow where
    DWD showed 0.4-1 mm/h green): radar sees snow brighter per mm of water, and DWD's
    composite converts it with a snow relation; with Z = 2000 S² the colours matched.
    That needs to know where it snows — planned with the rain/snow stars (0.20.0, the area's
    weather from Open-Meteo). Outside the coverage is grey where the four radar pixels
    around are mostly outside it. The picture is
    always as fine as `_maxImageSide` (1024) allows — ~2 map px a picture pixel; 0.18 drew
    3 picture pixels a radar pixel and let the GPU scale it up. Cost: the needed radar
    pixels (plus the kernel's 2 each way) are unpacked into a window once (`Float32List`s),
    averaged in two separable passes (unrolled inside), each picture pixel reads 16 rates
    and walks the 15 class bounds, the position steps linearly along a 16 px block; dry
    pixels are skipped early (`nearRain`: the B-spline is a weighted mean, so it can't
    reach 0.1 mm/h if none of its 16 does). On the dev PC (AOT, the picture the app plans:
    461 × 1024, the level/tiles `radarTilesFor` picks): 20-55 ms at zoom 8-15, ~100 ms at
    zoom 7 (level 1, 4 tiles — the most radar pixels averaged); the machine's speed varied
    2× between runs, so compare only within one run (`.cache/compare` was the scratch
    tool). 65 % (0.18 had up to 90 %) so streets show through, and the location dot
    gets a dark ring while the radar is on (`LivePositionMarker.haloColor`, `map_screen`
    `_dotHalo`): the dark style's cyan dot is close to the light-rain colours. Tests:
    `radar_raster_test` (a field linear in mm/h drawn exactly where it is, a pixel-by-pixel
    checkerboard one even colour, the sharp class edge at 15 and 40 dBZ rising
    monotonically and reaching only a few pixels out, a small shower keeping its core's
    class, a lone shower round, a missing neighbour tile — mutation-checked: no averaging,
    squares, unloaded pixels counted as dry, the 1 km kernel; these run on the DBZH
    fixture's grid, the raster only sees levels and the grid; the
    B-spline vs a straight blend on the averaged field isn't pinned, the difference is
    slight once averaged), `radar_palette_test` (DWD classes, Marshall-Palmer, the class of
    a rate agrees with the levels', RATE packing, one alpha), the ring in `live_track_marker_test`
    (rendered) and `radar_test` (on/off). Compared offline from real OPERA frames beside the
    rider's WarnWetter screenshot, and in 0.29.1 RATE beside DWD's WMS at zoom 8 and 10.
  * **Projection:** ellipsoidal Lambert azimuthal equal-area (`LaeaProjection`, Snyder),
    GeoKeys: centre 55° N 10° E, FE 1 950 000, FN -2 100 000, WGS 84; model origin (0, 0)
    at the top-left. Checked against EPSG Guidance Note 7-2's worked example (to the cm)
    and against DWD's radar for the same 5 minutes (echoes overlap best at zero shift).
    Overview pixel size = extent / width (3800/237 ≠ 16).
  * **Drawing: our own overlay widget, not a second mapsforge `TileView`** —
    `TileJobQueue._currentJob` is **static**, so two tile views abort each other's jobs.
    `RadarOverlay` (a `MapsforgeView` child *before* the marker overlay, so track and dot
    stay on top; `IgnorePointer`) renders one image for the screen plus half a screen around
    it at the current zoom (`rasterizeRadar` in `Isolate.run`; projection exact every 16 px,
    interpolated between), shown through mapsforge's `TransformWidget` (pinch/shift); it
    re-renders only on leaving that area, a zoom change or a new frame/tiles, and keeps the
    old image (scaled) meanwhile. `decodeImageFromPixels` with `rgba8888` takes
    **premultiplied** alpha (`radarRgbaTable`).
  * **When it downloads** (`RadarController`, one `_Feed` per source): only while on
    **and** the app is in the foreground (`appForegroundProvider`, shared with the TEMP
    tile); on switch-on / coming back it checks at once (unless the next frame isn't due
    yet), then at frame time + interval + delay — DWD + 9 min (picture 4-15 min old, dropped
    after 30, amber after 20), OPERA + 28 min (13-28 min old, dropped after 45, amber after
    30) — retrying after a minute (DWD) / 2 min (OPERA) when the next isn't out, every 2 min
    when unreachable; for OPERA `radarCandidateTimes` tries the last hour's slots from 10 min
    back. A failed tile isn't retried for 30 s (the overlay asks on every map move). Your
    position never goes out — only which tiles (the snow below sends grid-cell centres of
    the area shown). **Controller tests step the fake clock 10 s at a time with the fake
    timers** (`wait`): moving `now` to the end first and pumping the whole span made timers
    fire with a later `now` than their own time, and a 1-minute retry ran ~26 times.
  * **DWD's 2-hour forecast** (0.33.0; `RadarForecastBar`, `radar_forecast_bar.dart`).
    The same coverage holds DWD's nowcast: every analysis is moved on for 2 h in 5-min
    steps (`RadarProvider.forecastRange`; OPERA has none — its `tile` refuses an `issued`).
    **Always name the analysis** (`REFERENCE_TIME`, `DwdRadarSource.tileUri`'s `issued`, the
    picture's own time for an observed one): asked without it, a time ahead came from the
    *oldest* run reaching it — on 15 Dec 2026 +30 min matched the run made 90 min earlier
    (+5…+120 from one run all differ; +125 snaps to +120; for analyses pinned = unpinned at
    now, −30 and −60). A forecast frame is a `RadarFrame` with `issued` (`isForecast`).
    **Controller:** `openForecast` (bar at 0 = the picture), `showForecast(m)` (5-min steps,
    ≤ 120), `closeForecast`; `RadarState.forecastMinutes` (null = closed) and `.forecast`
    (the frame, null at 0 or without a DWD picture). Forecast frames are cached per step for
    the current DWD picture (`_forecastFrame`; a newer picture makes them all anew — the
    shown one reloads at once) and forgotten on close / radar off; `request(area)` also loads
    the shown step's tiles (`_loadForecast`, single-flight per step, failed tiles wait 30 s).
    `preloadForecast` loads every step in play order (from the one after the shown, wrapping)
    and `forecastReady(m)` says whether a step has its tiles. **`whenComplete(() => map.remove(k))`
    returns the future itself and waits for it — forever**: the cleanup is a block. While a
    forecast is shown, `drawn`/`shown` = [forecast]; the overlay draws it **alone** (no OPERA
    layer — it would mix two times) and reports no coverage (that would start OPERA for
    nothing); the snow stars are today's weather on the forecast's rain. Credit: "Forecast
    HH:MM" in `kRadarForecastColor` (light blue, never amber). **The bar** (above the credit
    line, over the bottom tiles — `map_screen` closes it when a ride starts): play/pause,
    a `Slider` 0-120 (24 divisions), "+35 min" over the time, ×. Playing steps every 700 ms,
    waits up to 6 beats for the next step's tiles, holds 2 at the end, then from 0; dragging
    pauses. Opened from the layers menu ("Rain forecast (2 h)", `radarForecastItem`, only
    with the radar on) or the sheet's "Show the forecast" (only on DWD's picture). Played
    through over a few rainy 280 km tiles, up to ~3 MB. Tests: `radar_controller_test`
    ("DWD's forecast": frames named with the picture, a newer picture, play order, close,
    no DWD picture / radar off), `dwd_radar_source_test` (REFERENCE_TIME in both requests),
    `radar_source_test` (OPERA refuses), widget `radar_forecast_bar_test` (slider, play
    waiting/holding/restart, drag pauses, nothing without a picture), the credit and the sheet,
    GUI `radar_test` (Munich → menu → +60 → tiles asked with time + REFERENCE_TIME, the
    overlay's `pictureTime`, the credit; played; closed → the picture again).
  * **Credit (CC BY):** `RadarCredit` on the OSM credit's line, to its left (the line is
    now a `Row`): colour scale, picture time or why there's none ("Radar …", "Radar
    offline", "No radar data"), then "· © DWD" / "· © EUMETNET" (whose pictures are drawn,
    `radarCredits`/`radarOwners`; DWD while there's none), each its own `Text` — on a narrow phone
    only the status is ellipsised, never the credit (the 320 dp emulator cut it to
    "© EU…" while it was one string). Since 0.20.0 the credits sit in a `FittedBox`
    capped at the line's width (smaller type rather than cut) and the scale is left out
    when the measured credits (`_creditWidth`) leave no room — `Flex.clipBehavior` doesn't
    stop the debug overflow error, so clipping wasn't enough. A tap opens
    `RadarInfoSheet` (`radar_info_sheet.dart`: legend of the classes, the snow marks, what's
    sent, the sources with their links). About has `radarCreditTile` (DWD: source, licence,
    "smoothed and recoloured", DWD's legal notice) and `radarOperaCreditTile` (EUMETNET).
    NOTICE.md lists both. `test/fixtures/dwd/` holds three real answers of 14/15 Dec 2026
    (the time JSON, a WCS tile over Munich in rain, 3.7 KB, and one over Graz, -999).
    `test/fixtures/opera/` holds the head of a real
    DBZH frame (30 KB) and a real RATE frame (49 KB) — header + the 16 km overview — with
    their CC BY note; the controller and source tests use the RATE one.
  * Tests: unit (`laea_projection_test`, `cloud_geotiff_test` — real fixture + synthetic
    COGs from `test/support/test_cog.dart`, `radar_palette_test`, `radar_frame_test`,
    `radar_raster_test` — per-pixel against exact projection, `radar_source_test` — range
    requests via `rangeServingClient`, RATE file names, 15-min slots, mm/h packed,
    `radar_controller_test` — schedule (due 13 min after the next slot), offline, max age,
    background, tile retry; DWD's 5-min schedule and 30-min age, OPERA only beyond DWD or
    while DWD has none; `dwd_radar_source_test` — the grid, `readGeographicTiff` on the real
    answers and synthetic ones (`buildTestGeographicTiff`: tiled/strips, endianness,
    transformation/tie point, refused projections), the requests (fixed point, box, time,
    scaleSize only below level 0), mm/5 min ×12, -999 and no-data; the layered group in
    `radar_raster_test`; mutation-checked in 0.29.1 and 0.32.0), widget (`radar_credit_test`, radar switch + About credit in
    `settings_screen_test`), GUI `integration_test/radar_test.dart` (since 0.32.0 a fake
    DWD map server too: over Monaco — beyond DWD — only DWD's time is asked and OPERA's
    picture is drawn and credited; a fix in Munich → DWD's tile, "© DWD" with its time, no
    more OPERA requests; layers menu → a
    synthetic OPERA frame with rain over Monaco, served through the real source, is drawn;
    off again). `map_test` now opens Manage maps through the layers menu.
  * **Snow: stars and snow's own colours** (0.20.0; `lib/core/weather/precip_type.dart`,
    `precip_grid.dart` pure + unit-tested, `PrecipController` in
    `features/radar/application/precip_providers.dart`; switch `AppSettings.radarSnow`, on
    by default, Settings → Appearance under the radar switch). The rider wanted to see rain
    vs snow "rather for the area around where I probably will go", stars like the DWD app.
    * **Grid:** points every 0.05° (`PrecipPoint`, named by finest-grid indices so a value
      fetched zoomed in is reused zoomed out), every 2^k of them for big areas
      (`precipStepFor`: ≤ 64 points in the picture, ~16 on screen). The snow share (rain 0,
      sleet ½, snow 1) is blended bilinearly between points **over those with a value**
      (`PrecipField.shareAt`) — smooth, so colours and stars fade instead of following
      grid lines.
    * **Type** (`classifyPrecip`): Open-Meteo `current=temperature_2m,dew_point_2m,rain,
      showers,snowfall,weather_code` (6 variables: one call each; > 10 count more). The
      model's own split where it has precipitation (snow / rain / both = mixed; freezing
      rain or drizzle, WMO 56/57/66/67 = mixed); model dry but radar wet → wet-bulb
      (one-third rule): ≤ 0.5 °C snow, ≤ 1.5 °C mixed. Not `snowfall_height`: 470 m in
      Innsbruck (584 m) while it rained at 4 °C.
    * **Drawing** (`rasterizeRadar` with `RadarRasterJob.precip`, returns `RadarRaster`):
      the share is computed on the 16 px projection grid and stepped per pixel; the
      averaged rain rate R becomes (1-f)·R + f·√0.1·R^0.8 (Z = 200 R^1.6 = 2000 S²,
      Gunn-Marshall) — converting after averaging, not per radar pixel, is an
      approximation that keeps it to one field. Marks: one per 14 map-px square at a
      hash-jittered spot (`_hash` of the square, so they're fixed to the map), kept on rain
      pixels with f ≥ 0.75 (star) or 0.25-0.75 (star or drop by hash); drawn by the
      overlay's painter with `drawRawPoints` (strokes for six-armed stars, round points for
      drops), white over a dark edge. The raster also returns `wanted`: the grid points
      around every 16 px sample where the (unconverted) rate ≥ 0.1 mm/h.
    * **Fetching:** the overlay calls `want(wanted)` after each picture; the controller
      asks only for points without a value from the last 15 min, nearest the map's middle
      first, ≤ 36 a request, ≤ 1000 points an hour (Open-Meteo doesn't document whether a
      multi-location request counts once or per location — budgeted as per location; free
      limits 600/min, 5000/h, 10000/day per IP), only with radar + snow on and the app in
      the foreground, values kept 1 h, a failure waits 2 min; switching off forgets them.
      Each fetch bumps `PrecipState.version`, which is part of the overlay's plan → the
      picture is drawn again with the values (first drawn as rain).
    * **Credit:** " · Open-Meteo" on the radar's line while values are in use (CC BY asks
      for it next to the data); the sheet links open-meteo.com and the licence. About's
      Open-Meteo tile mentions the radar; NOTICE.md's row too.
    * Tests: unit (`precip_type_test`, `precip_grid_test`, the multi-point request and a
      real two-point answer in `open_meteo_test` — `test/fixtures/open_meteo/`,
      `precip_controller_test` — fake clock: cache, nearest first/batches, retry, budget,
      off/background; the snow group in `radar_raster_test` — snowfall scale, a star a
      square, stars only on rain with enough snow, fixed to the map, wanted points;
      mutation-checked), widget (`radar_info_sheet_test`, credit incl. a narrow line with
      both credits, the switch in `settings_screen_test`), GUI `radar_test` (an Open-Meteo
      answer with snow through the real client: only 0.05° points sent, stars drawn, the
      credit, the sheet). The look was compared offline on the rider's Holzkirchen
      snowfall (colours then matched DWD's); not yet seen on a phone.

* **TEMP tile — current temperature** (0.19.0; `lib/core/weather/open_meteo.dart` pure +
  unit-tested, `lib/features/weather/`). `HomeTile.temperature` (id `temp`), added like any
  tile; an older app drops the unknown id from a synced layout (`HomeLayout.fromJson`).
  * **Source: Open-Meteo** `current=temperature_2m` (`timeformat=unixtime`, `timezone=GMT`;
    answer checked to be °C, read as UTF-8 whatever the headers say). Chosen over DWD/Bright
    Sky: gridded values at any point (Austria too), one simple API that the route forecast
    can reuse (several coordinates per request). Terms: free API non-commercial only, limits
    per IP (10 000/day — per phone), CC BY 4.0 with "a link next to any location Open-Meteo
    data are displayed".
  * **What's sent: `WeatherPoint`** — the fix snapped to a 0.02° grid (~2 km, the models'
    own grid) and its height rounded to 10 m (`elevation=`, Open-Meteo's downscaling: 520 m
    lower read 3.4 °C warmer in Munich). No height → parameter left out (90 m DEM of the
    snapped point). **A height must be real**: the emulator's fixes say 0 m (TEMP read sea
    level there), and on iOS geolocator turned "no valid height" into 0.0 — now null in
    `AppleLocationService.toSample` (`altitudeAccuracy > 0`), which also fixed ELEV/climb.
  * **When (`WeatherController`, `currentWeatherProvider`, autoDispose):** alive only while
    a TEMP tile watches it, asks only in the foreground (`appForegroundProvider`, shared with
    the radar): at the first fix, then every 15 min (`refreshEvery`), or 5 min after the last
    request once in another cell (`refreshAfterMove`); a failure retries after 2 min, a value
    older than 2 h (`maxAge`) is dropped. Every check that isn't due **arms the timer for
    when it is** — a check that came early (clock change) used to end the refreshing.
  * **Credit:** "Open-Meteo" on the tile's label line (`MapStat.detail`, which now
    **scales down instead of ellipsising** — on a ~110 dp tile it was cut to "Open-M…";
    CHAIN's Σ benefits too); a tap opens `WeatherInfoSheet` (value with one decimal and its
    time, what is sent, "Weather data by Open-Meteo.com" + CC BY links); About has
    `weatherCreditTile`; NOTICE.md lists it.
  * Tests: unit (`open_meteo_test` — snapping, request, real answer, errors;
    `weather_controller_test` — fake clock: first fix, 15 min / move / retry / max age,
    background, gone with the tile; mutation-checked), widget (TEMP group in
    `home_overlay_test` incl. a 330 px screen, `weather_info_sheet_test`, About credit,
    `formatTemperature`), GUI `integration_test/weather_test.dart` (TEMP added in the
    editor, an Open-Meteo answer through the real client, the snapped request, the sheet).
    Checked on the emulator against the real API (Munich, tile + sheet).

* **WIND tile** (0.22.0; `lib/core/weather/wind.dart`, `lib/core/metrics/travel_heading.dart`
  pure + unit-tested, `wind_providers.dart`, `wind_arrow.dart`). Asked for by the rider: "whether
  you're currently facing headwind, from behind or the side, like some arrow and colour".
  * **The wind** rides on the TEMP tile's request: `OpenMeteoClient.currentVariables` =
    temperature, `wind_speed_10m`, `wind_direction_10m`, `wind_gusts_10m` (4 variables, one
    call; `CurrentWeather.windKmh/windFromDegrees/gustKmh`, null if missing; km/h checked).
    Same `currentWeatherProvider` (15 min / 5 min after a cell change), so TEMP and WIND
    together cost one request. The model's 10 m wind — near the ground it's less (the sheet
    says so).
  * **Direction of travel** (`TravelHeading`, `travelHeadingProvider`, autoDispose): there is
    no GPS course in `GeoSample`, so it's the bearing from the last accurate fix ≥ 25 m back
    (positions of the last 30 s) to the newest — over 25 m a few metres of noise turn it by
    degrees, not a side, and a turn shows within ~4 s at 25 km/h. Only at ≥ 2 m/s (the fix's
    speed, else from the distance to the previous fix); stopped, the last direction is kept
    for 60 s (a traffic light), then there is none; `isAccurateEnough` fixes only.
  * **Sides** (`windSideOf`): < 5 km/h calm; within 45° of straight ahead = head, within 45°
    of behind = tail, else side — only for the sheet's words now. **Colours** (since 0.26.0,
    asked for by the rider: "depend on the relative wind speed facing or from behind"):
    `windColor(headwindPart(kmh, from, heading))` — the wind's part along the way
    (speed × cos of the angle; + into the face, − from behind), white60 → amber
    `0xFFFFD54F` at 10 km/h → red `0xFFFF6B6B` at `kFullWindKmh` (20) into the face,
    white60 → light green at 10 → green `0xFF81C784` at 20 from behind; straight across
    stays neutral. Used by WIND, TEMP/WIND, the weather sheet, the route forecast's arrows
    and the arrow at the dot (neutral white there). 0.22-0.25 coloured by side (head red,
    side amber, tail green), whatever the strength. The
    arrow (`WindArrow`, `Icons.navigation` turned `windArrowDegrees`) points where the wind
    **blows**, the way ahead up (a headwind points down, at the rider). Standing still the
    tile shows where the wind comes from as a compass word (`compassName`, 8 points) instead
    of an arrow — a north-up arrow would read as relative. Tap → the TEMP/WIND sheet ("Weather
    here", now scrollable — the wind line made it overflow on the 320 dp emulator): speed,
    gusts, from where, "Riding W: from behind (25 km/h pushing)" / "against you (16 km/h
    head-on)" — the part along the way the colour shows.
  * Tests: unit (`wind_test`, `travel_heading_test` — noise, turns, the traffic-light hold,
    bad fixes, no speed; the wind in `open_meteo_test` with a real answer
    `test/fixtures/open_meteo/current_wind.json`; mutation-checked), widget (WIND group in
    `home_overlay_test`, the wind in `weather_info_sheet_test`), GUI
    `integration_test/wind_test.dart` (WIND added in the editor, an Open-Meteo answer with an
    easterly, ride east → red arrow at the rider, west → green forward, the sheet). Not yet seen
    on a phone.
* **Weather along the followed route** (0.21.0; `lib/core/weather/hourly_forecast.dart` +
  `lib/features/weather/domain/route_weather.dart` pure + unit-tested,
  `route_weather_providers.dart`, `route_weather_strip.dart` / `route_weather_sheet.dart`).
  The third weather use case (after TEMP and the radar): what the rider will meet further on.
  * **Stops** (`routeWeatherStops`): the route's start, every 5 km and its end (an end
    within a quarter spacing of the last stop takes its place), at most 40 (longer routes
    spread them); each with the route's direction over ±300 m (for head/tailwind) and its
    GPX height. Sent as `WeatherPoint`s (0.02° grid, height to 10 m, like TEMP); stops in
    the same cell at the same height are asked once (the demo loop is one cell).
  * **Request** (`OpenMeteoClient.forecastUri`): all stops in one, `hourly=` 7 variables
    (temperature, precipitation, its probability, snowfall, weather code, wind speed and
    direction), `past_hours=1`, `forecast_hours=48` (a ride planned for tomorrow),
    `elevation=` only when every stop has a height (the lists must match).
  * **Reading a moment** (`HourlyForecast.at`): temperature and wind interpolated (wind as a
    vector, so 350°/10° blend to north); precipitation, probability, snowfall and code are
    Open-Meteo's **preceding-hour** values, so a moment reads the entry ending after it (on
    the hour: the one ending then). `wet` = ≥ 0.1 mm or ≥ 50 %; `snowy` = snowfall or a snow
    code. `headwindKmh(bearing)` = speed × cos(from − bearing), positive into the face.
  * **Arrival times** (`RoutePace.of`, first that applies): this ride's average once it has
    gone 3 km (≥ 1.5 m/s); the route's own times (a timed GPX, e.g. Komoot's plan); the
    rider's usual speed (`usualSpeedMps`: distance over moving time of the last 10 finished
    rides ≥ 5 km, of the active bike if it has any); 25 km/h (`GhostRider`'s default).
    **From where** (`routeWeatherFromMeters`): riding = the place on the route; not riding =
    the start, unless on the route ≥ 1 km from either end (a loop's start is its end too —
    `RouteNavigator` may put a rider at home at the loop's end). Not riding, the sheet offers
    a departure (`routeDepartureProvider`, in memory: now / in 1, 2, 4 h / tomorrow 9:00).
  * **The view** (`routeWeatherProvider`): "here" (the nearest stop's forecast, now) plus
    every stop more than a quarter spacing ahead, re-made on a minute tick and when the
    place on the route moves 100 m; `RouteWeatherSummary` → the tile's line ("Rain in 12 km
    · ~14:35", "Snow now · dry in 15 km", "Rain to the end", "Dry to the end").
  * **When it asks** (`RouteForecastController`, autoDispose — alive only while the WEATHER
    tile or the sheet watches it): only in the foreground; at once for a new route, then
    hourly; a failure retries after 2 min; a forecast older than 6 h is dropped (also while
    offline). Budget: ≤ 40 locations an hour.
  * **UI:** `HomeTile.routeWeather` (id `route_weather`, wide, shown only while following,
    like ROUTE): bars for rain (blue) / snow (white) — faint for "likely" — the temperature
    line with its high/low (once if they round the same), wind arrows along the bottom with
    the route running to the right (coloured like the WIND tile, `windColor` of the
    stop's `headwindKmh`), "Open-Meteo"
    in the header (CC BY). Tap, or the follow menu's "Weather along the route": the sheet
    (a row per stop: distance, time, WMO icon, °, mm or cm · %, wind arrow with the route
    running up, km/h; what's sent; links).
  * Tests: unit (`hourly_forecast_test`, the route group in `open_meteo_test` with a real
    two-point answer `test/fixtures/open_meteo/route_two_points.json`, `route_weather_test`,
    `route_forecast_controller_test` — fake clock: one request, hourly, dedupe, offline +
    stale, background, new route, departure, riding; mutation-checked), widget
    (`route_weather_widgets_test`, the WEATHER group in `home_overlay_test`), GUI
    `integration_test/route_weather_test.dart` (demo route, tile added in the editor, an
    Open-Meteo answer through the real client, the 0.02° request, the sheet, a later
    departure, the follow menu). Not yet seen on a phone.

* **Combined tiles, and the RIDE profile's header** (0.23.0; asked for "to reduce the number
  of widgets needed"). All old tiles stay; these are added.
  * **Combined tiles look like CHAIN since 0.25.0** — one value big, the other small at the
    right of the label line (`MapStat.detail`, with `detailColor`/`detailLeading`). 0.23.0
    put both values on the value line (`MapStatPart`, removed); the rider didn't like it.
    **AVG/MAX** (`HomeTile.avgMaxSpeed`, id `avg_max`; shown label "AVG"): AVG as on its own
    tile, "MAX 41.26" as the detail. **TEMP/WIND** (`HomeTile.tempWind`, id `temp_wind`,
    picker label "TEMP/WIND" — "AIR" in 0.23/0.24; shown label "TEMP"): the temperature big,
    the wind as the detail ("18 km/h" after a small `WindArrow` in the side's colour; standing
    "W 18 km/h"), from the same `currentWeatherProvider` — TEMP, WIND, TEMP/WIND and the map
    arrow together cost one request. Its label line has no room for the "Open-Meteo" credit,
    so it's on the map's credit line (`WeatherCredit`, below).
  * `MapStat`'s label scales down (leaving `_minDetail` 30 dp to a detail) instead of
    overflowing, and **both lines keep their full-size height** (measured with a
    `TextPainter`, as a `Text` lays them out — a guessed `fontSize × 1.2` was 0.08 px off and
    the widget test caught it): a scaled-down line doesn't make its tile shorter than the rest
    of its row.
  * **RIDE profile** (`ElevationProfileStrip.stats`): ELEV (shown before a ride too), CLIMB
    and GRADE in the header, one line scaled down as a whole (strip 88 dp instead of 76);
    high/low labels at the chart's right for both profiles. **Speed colours:** each live
    `ProfilePoint` carries `speedMps`, the mean of the fused speeds since the point before
    (`ElevationProfileBuilder`; merged weighted by fix count when it halves), and
    `profileSpeedBands` (`track_segments.dart`, beside `RideSpeedTrack.bands` — one place for
    the colouring) turns them into the ride details' bands (`buildTrackRuns` +
    `speedColorArgb`). A route's profile has no speeds and keeps the theme colour.
  * **Gradient** (`GradeMeter`, `elevation.dart` → `RideElevation.gradePercent` →
    `RideMetrics.gradePercent`): least-squares slope of the **raw** GPS height over distance
    for the last **150 m**, shown from 90 m, whole percent, changed only once the slope is
    0.8 % away from the shown value; fed only moving (≥ 0.3 m/s, like the climb) and only
    with growing distance, so a stop keeps it; only during a ride. Chosen on the A33 backup
    (`~/cycle-backups/a33_20261014_post_upgrade.sqlite`): against a reference profile
    averaged from 54 rides of one commute, the error (median / one in ten) was 3.7 / 12 % over
    50 m, 1.8 / 6 % over 100 m, 1.3 / 4.3 % over 150 m, 1.0 / 3.3 % over 200 m; without the
    hysteresis the shown value changed every 2.5 s, with it every 5 s. Those heights are
    whole metres (before 0.9.0's NMEA heights); re-run such a replay on newer rides, or look
    at the iPhone's, before shortening the window.
  * **A followed route's gradient** (0.24.0, `FollowRoute.gradeAt` → `routeGradeProvider`):
    from the GPX's own heights over **100 m centred** on the rider's place on the route
    (`RouteProgress.traveledMeters`; the window is cut short at the route's ends; null
    without heights or off the route) — **turned round when riding against the route there**
    (`gradeForRider`: the travel heading vs. the matched segment's bearing, > 90° apart):
    `RouteNavigator` is stateless and matches the nearest segment, which on an out-and-back is
    either leg, and a route can be ridden backwards; same road, same heights, opposite sign.
    No heading yet = the route's way. Planned heights come from a terrain model — smooth,
    no lag — so the window barely matters: on a 45 km Komoot GPX (a point every ~30 m) the
    shown percent changed ~4 times a km at 50, 100 and 200 m alike. The ROUTE profile's
    header shows it (TO GO: climb + distance left, then GRADE; a `ProfileStat` with an empty
    label goes on from the one before), and **RIDE's GRADE prefers it** over `GradeMeter`'s
    while on such a route. Tests: `gradeAt` in `follow_route_test`, the ROUTE header and
    RIDE's choice on/off the route in `home_overlay_test` (mutation-checked), GUI
    `integration_test/route_profile_test.dart` (a GPX with heights imported through the follow
    menu, ridden with flat GPS heights: 8 % up, -4 % down, off the route the GPS's 0, back down
    the hill -8). `tool/itest` turns desktop Linux off in its throwaway container: Flutter
    otherwise downloaded the Linux engine every run, and that download stalled twice.
  * **Wind arrow at the location dot** (0.26.0; 0.25.0 had a 56 dp widget at a fixed spot
    below the top tiles — the rider asked for "a small arrow next to the current location
    showing the wind speed instead"; switch `AppSettings.windArrow`, off by default — the
    layers menu's "Wind arrow" and Settings → Appearance). Asked for because the tiles' arrows
    only show while riding (they're relative to the direction of travel; standing they show
    a compass word). `mapWindProvider` (`weather/presentation/map_wind.dart`, null while off —
    then it doesn't watch the weather at all) → `MapWind` (where it blows **north up**,
    `windArrowDegrees(from, 0)` — the map never rotates; colour `windColor` with a white
    neutral; label "18 km/h") → `LivePositionMarker.wind`, set from `map_screen` with
    `ref.listenManual` + `requestRepaint`, never a widget rebuild per fix. Drawn on the map
    canvas with the dot (so it pans/zooms with it, the same size on screen at every zoom): a
    24 px arrow turned where the wind blows, dark edge, the speed (12 px bold, dark edge)
    further out; it isn't tappable (the credit and the tiles open the sheet).
    **Where: beside the dot, off the lines** (0.26.1, `WindSpot` in `wind_spot.dart`, pure +
    unit-tested). 0.26.0 put it on the dot's upwind side pointing at it, i.e. on the route
    ahead in a headwind and on the track behind in a tailwind — the rider: "should always
    [be] next to the dot so it does not overlap with the track and/or route". One of 8
    places around the dot (screen bearings 0…315); each scored by how far the nearby
    segments stay from the arrow's room (a circle) and the speed's (a capsule). The lines:
    `LivePositionMarker.avoid` = the track and the route (both `MapLine`: `segmentsNear` in
    absolute pixels, `lineVersion`; set in `map_screen` `_onRouteChanged`), plus, while
    riding, the **way ahead** (a virtual segment along `MapWind.headingDegrees`, route or not
    — it's the road to come). Kept where it is while still clear (no hopping); else the
    first clear one beside the way (right, then left, then the diagonals behind, then
    ahead); else the clearest. Re-chosen only when the dot's pixel, the zoom, a line's
    version, the label or the heading's 45° bucket changes, not on every pan frame.
    **Credit:** `WeatherCredit` ("Open-Meteo", the OSM credit's style, tap = the
    weather sheet) left of the OSM credit while the arrow is on or the layout has TEMP/WIND
    or POWER (0.28.0, it uses the wind), except while the radar's credit already names Open-Meteo (snow data in use). Tests:
    `map_wind_test` (the colour scale — exact stops, monotonic; the provider: off = no
    weather asked, north up whatever the heading, colours, mph; the credit's rule),
    `wind_spot_test` (no lines → right of the way; on a road → beside it; a turn just ahead
    → the other side; never ahead while riding; kept while clear; the speed's room counts;
    the clearest in a tangle), `live_track_marker_test` (rendered with a real track and
    route: into a headwind and with a tailwind beside the road, pointing the wind's way, the
    speed further out; east–west road → below it), `headwindPart` in `wind_test` —
    mutation-checked (choice ignoring the lines, the old upwind place); the switch
    in `settings_screen_test`, the setting in `app_settings_test`, GUI `wind_test` (layers
    menu → the dot's arrow points west in a 25 km/h easterly while the tile arrows turn with
    the rider; red into it, green with it, neutral across; riding east it's south of the dot,
    after turning north — the track now south — east; one request; the credit; off
    again).
  * **Heights from a terrain model instead of the GPS — tried, not adopted (2026-12).**
    Copernicus GLO-30 (free licence, attribution; on AWS as 1° COGs, `copernicus-dem-30m`,
    float32 Deflate + predictor 3, 1024 px tiles, ~41.5 MB a 1° tile; the 90 m one ~5 MB)
    against the 54-ride commute reference above: heights within 1.8 m median / 4.6 m one in
    ten, gradient over 150 m 1.3 / 4.6 % — no better than the live GPS window — and the worst
    places are all the model being **higher** (up to +27 m): it's a **surface** model (trees,
    buildings). Worth trying only with a **bare-earth** model (LiDAR DTMs: Bavaria's DGM1,
    Austria's 10 m ALS DTM; compiled e.g. by "Sonny" as .hgt, which OpenAndroMaps uses, but
    the licence for an app to redistribute is unclear). The vendored mapsforge has no
    hillshading/.hgt code, so a model wouldn't come with the map either.
  * Tests: unit (`GradeMeter`, the builder's speeds and `RideElevation` in `elevation_test`,
    `profileSpeedBands` in `track_segments_test`), widget (AVG/MAX, TEMP/WIND and the RIDE header +
    speed colours in `home_overlay_test`, incl. 320 px screens), GUI (`home_layout_test`: AVG/MAX
    added, a 20 % hill then flat — GRADE 20 then 0, the profile in 18 km/h's colour;
    `wind_test`: TEMP/WIND beside WIND, same request, same arrow). Not yet seen on a phone.

* **Weather for rides** (0.27.0; `lib/core/weather/ride_weather.dart` pure + unit-tested,
  `features/weather/application/ride_weather_providers.dart`, `tracks/presentation/widgets/
  ride_weather_card.dart` + `ride_wind_marker.dart`). Asked for by the rider (wind and
  temperature "recorded in the statistics", wind arrows along the track) — and the input the
  planned power estimate needs. Opt-in: `AppSettings.rideWeather` (Settings → Data), off by
  default, since it sends where and when every ride was.
  * **Fetched after the ride, not sampled live**: works whatever tiles were on, for past rides
    too, and gives the models' hourly values instead of the "current" ones. One request per ride:
    `rideWeatherPlaces` = start, every 10 km, end (an end within 2.5 km of the last place takes
    its spot; ≤ 12, a longer ride spreads them), as `WeatherPoint`s (0.02°, height to 10 m;
    duplicate cells asked once); `rideWeatherHours` = the whole hours around the points' times
    (`start_hour`/`end_hour`). 7 hourly variables (`OpenMeteoClient.pastVariables`, incl.
    `wind_gusts_10m`, "preceding hour max" like precipitation → `WeatherAt.gustKmh` reads the
    hour's entry). Rides that ended < 60 days ago (`RideWeatherController.recentFor`) go to the
    forecast API (it surely has the last hours), older ones to the Historical Forecast API
    (checked live 2026-12: both answer several places in one request and cover 2021 → this
    morning). On the A33's ~840 rides (median 9 km) that's ~2700 places in all.
  * **Stored raw, derived at display**: table `ride_weathers` (schema **v7**, `RideWeatherRow`,
    `trackId` PK + FK cascade, `rideEndedAt`, `fetchedAt`, `data` = `RideWeather.toJson` or
    null = "Open-Meteo has nothing"). **Not synced** (derived; each phone fetches its own) and
    dropped by `purgeTrack`. `tracksNeedingWeather` = finished, live, unpurged rides with no row
    or a row whose `rideEndedAt` differs from the ride's `endedAt` — so a **continued** ride is
    fetched again, while "Recalculate ride distances" / "Clean GPS spikes" (no new hours) are
    not. The summary (`RideWeatherSummary.of`: temperature min/avg/max over the ride's time,
    wind mean + vector direction, max gust, rain = the hour's mm × time ridden in it, the share
    of moving time with the wind against/across/behind/calm per `windSideOf` and the mean
    `headwindPart`), the map arrows (`rideWindArrows`) and the picked point's weather all come
    from `RideWeather.at(metres, time)`: blended between the two places around (wind as a
    vector). The direction of travel per point (`rideHeadings`) is the live `TravelHeading`'s
    rule (bearing from 25 m back within 30 s, only at ≥ 2 m/s).
  * **When (`RideWeatherController`, listened from `main()` 20 s after launch):** only with the
    setting on, the app in the foreground and **no ride recording**; newest ride first, woken by
    every change to `tracks` (a stop, a continuation, sync, import); one request at a time, 3 s
    apart, ≤ 600 places an hour (budgeted per place, like the radar snow — Open-Meteo doesn't
    say how a multi-place request counts), 2 min after a failure; an HTTP 400
    (`WeatherUnavailable.rejected`) stores "nothing" so the ride isn't asked again. Pacing is
    `rideWeatherPacingProvider` (tests shorten it). Settings shows the count still waiting.
  * **UI:** Stats tab: `RideWeatherCard` (or why there's none: off / on its way / no data);
    Map tab: `RideWindArrowsMarker` — 16 px arrows (`paintMapWindArrow`, shared with the dot's
    arrow) every ~70 screen px at whole multiples of a distance that halves per zoom step (so
    zooming keeps every arrow), north up, `windColor` of the wind along the way there (white
    across/standing), **12 px right of the way the rider went** (`offsetPx`; at the point where
    they stood, on the track) — on the line they hid the speed colours, and on an out-and-back
    the two ways' arrows (red one way, green the other) sat on top of each other;
    `RideWindLegend` (coloured dots, not arrows — an arrow in the key would read as a
    direction: "Wind ● against ● behind · Open-Meteo", CC BY next to the data) and a
    `rideMapWind` button (in-memory) to hide them; the picked point's line adds
    "· 11 °C · wind 20 km/h E". Ride details stay metric like the rest of that screen.
  * Tests: unit (`ride_weather_test` — places, hours, JSON, blending, summary shares/rain/
    temperature, arrows nesting, the request and a real two-place answer
    `test/fixtures/open_meteo/past_two_points.json`, 400 vs 429/502; `ride_weather_controller_
    test` — newest first, recent vs archive, off/background/recording, a ride stopped later,
    offline retry, refused, no points, the budget, a continuation, purge/cascade;
    `ride_wind_marker_test` — rendered: west-pointing, red out, green back, right of the way,
    nesting on zoom; mutation-checked),
    widget (`ride_weather_card_test`, the switch in `settings_screen_test`), GUI
    `integration_test/ride_weather_test.dart` (switched on in Settings → the June ride from the
    archive with its 0.02° places and heights; a ride recorded east then west → the forecast API
    right after the stop; its Stats, its map's arrows/legend/button, the picked point's
    weather). Widget tests that show `TrackDetailScreen` must stub `rideWeatherProvider` (a
    drift `watch` inside `testWidgets` hangs). Seen on the emulator with the real API (a ride
    over Monaco out and back: the card, the arrows either side of the track); not yet on a
    phone. **An emulator ride along one exact latitude draws no track** on the ride map (the
    start/finish dots and the wind arrows do; weather on or off) — give scripted `geo fix`
    rides a metre or two of wander.

* **Power estimate** (0.28.0; `lib/core/metrics/power_estimate.dart` + `ride_power.dart`,
  `lib/core/models/bike_kind.dart`, pure + unit-tested; `lib/features/power/`). Asked for by
  the rider: "given the wind, speed and gradient — and a possible bicycle and rider weight:
  could we do a rough calculation for the watts". For riders without a power meter; a
  meter's reading always wins where there is one.
  * **Model** (Martin et al. 1998, `powerParts`): climbing m·g·sin(atan(grade))·v, rolling
    Crr·m·g·cos·v, air ½ρ·CdA·(v+w)|v+w|·v (w = the headwind part along the way),
    speeding up m·a·v; pedal power = max(0, sum) / 0.97 (`kDrivetrainEfficiency`) — the
    legs never put in negative watts, so a descent reads 0. **The wind at the rider is
    0.55 × the model's 10 m wind** (`kWindAtRider`, a log profile with 0.1 m roughness,
    ~1.2 m up). Air density from the barometric height formula and the weather's
    temperature (`airDensity`, 15 °C without one). Below 1 m/s (`kPowerMovingMps`) it's 0.
  * **Bike kinds** (`BikeKind`, CdA m² / Crr of its usual tyres / typical kg): road
    0.32 / 0.0045 / 9, gravel (drop bar) 0.35 / 0.0055 / 10 (the fallback,
    `BikeKind.fallback`), trekking / fitness (flat bar) 0.42 / 0.007 / 14, mountain
    0.45 / 0.009 / 14, city / upright 0.55 / 0.0075 / 17, e-bike 0.55 / 0.008 / 24 (rider
    and motor together). Gravel and trekking were one kind until 0.30.0 ("Gravel /
    trekking", 0.38 / 0.006 / 12, id `gravel`, the fallback so never written): it reads as
    gravel. **Tyres** (0.30.0, `BikeTyre`, `BikeSettings.tyre`, null = the kind's typical):
    the rolling resistance is the tyre's far more than the bike's — race 0.0035,
    all-season 0.0045, gravel 0.0055, touring 0.008, knobbly 0.009, spikes 0.013. From
    Bicycle Rolling Resistance's drum (GP 5000 S TR 28 0.0029, GP 5000 All Season TR 28
    0.0037, G-One RS ~0.0047, Marathon ~0.0064 / Marathon Plus ~0.0076, a non-studded
    winter tyre 0.0084) × 1.2 for real tarmac; studded tyres were never measured there, so
    theirs is a guess above the winter tyre's. Read the estimate's values through
    **`BikeSetup`** (`crr` / `cdaM2` / `bikeWeightKg`: the bike with the wheel set on it,
    see "Wheel sets"), never `kind.crr` or the bike's own `BikeSettings`. A bike's own tyres
    apply to all its rides without a wheel set (like kind and weight); for tyres that change
    with the season, the rider uses wheel sets, which keep each ride's own. Per bike in `BikeSettings.kind` + `weightKg` + `tyre` (null = the
    kind's typical, `effectiveWeightKg`), so they **sync with the bike settings**; JSON
    writes `kind` only when not the fallback, `weight_kg` and `tyre` only when set. **The rider's weight is
    local** (`AppSettings.riderWeightKg`, 75 kg default, 20-250) — it's the person's, not
    the bike's. Edited in Settings → Bikes ("Your weight") and the bike's settings'
    "Power estimate" section (`power_dialogs.dart`), or from the sheet.
  * **Live** (`livePowerProvider`, autoDispose, alive while the POWER tile or its sheet
    watches it): fed on every `rideMetricsProvider` change with the current speed, the
    gradient shown (**the followed route's first**, `routeGradeProvider`, else
    `RideMetrics.gradePercent`, which only exists while recording, else flat), the wind
    along the way (`currentWeatherProvider` + `travelHeadingProvider`, which it keeps alive
    — the same request as TEMP/WIND, so nothing new is sent), the active bike with the
    wheel set on it now (`activeBikeSetupProvider`) and the rider. `LivePowerEstimator` averages the parts over 5 s; the acceleration is from the
    speed ≥ 3 s back (only if 0.5-9 s old). The clock is `powerClockProvider` (the GUI test
    runs it on the fixes' own time — it sends a second's fixes every 50 ms, which on the
    wall clock read as a 2100 W sprint). `HomeTile.estPower` (id `est_power`, label POWER,
    picker "Power (estimated)"): rounded to 5 W with "est.", the meter's reading with
    "meter" while a power sensor reports. Tap → `PowerInfoSheet`: the parts in W (negatives
    with "−"), the inputs in words, the rider's weight (editable) and the bike (opens its
    settings), how rough it is (±20 % or more), the Open-Meteo link.
  * **Per ride** (`ridePowerOf`, `RidePowerCard` on the Stats tab before the weather):
    interval by interval over the saved points with the **ride's** bike and the wheel set
    on it when the ride **ended** (`bikeSetupLookupProvider(id, at: endedAt)`), the gradient from its heights (`rideGrades`: centred
    least squares over 150 m **or at least 15 fixes** (`kRideGradeMinFixes`), of heights
    each the **median of five**; null under 60 % of the window or < 3 heights; ends filled
    from the nearest), and with "Weather for rides" its wind along the way
    (`RideWeather.at` + `rideHeadings`) and temperature. **Why the median and the 15
    fixes** (0.29.0): the A33's July 2026 rides have a fix every 3 s and heights jumping
    10-30 m between fixes; 150 m at 45 km/h held 3-4 of them and the fit read +5 % on a road
    falling 6 % — a fast descent is a near-cancellation (air ~700 W vs gravity ~750 W at
    50 km/h), so it became a 1000 W "climb": best minutes up to 960 W, a best 20 min of
    818 W, ride averages up to 483 W. Speeds: **the median of five** (a glitch's fix or
    two), then averaged over 5 samples, **the acceleration over 9**: GPS speeds jitter, and
    over 5 the A33's rides spent a median 6.5 % of their work "speeding up", over 9 ~5 %
    (their stops are in that). A gap > 10 s counts d/dt and no acceleration. **Shown as `MetricTile`s like the tab's other stats**
    (0.33.0; `StatGrid`, `stat_grid.dart`, the tab's 2-column grid of 100 dp rows, shared):
    "Avg power" + the best efforts, then "Work" kJ and "Food energy" kcal in a row of their
    own, with a line on why they're about the same number (kcal = J / 0.24 / 4184: muscles
    ~24 % efficient, 1 kcal = 4.184 kJ — the rider took 114 kJ = 114 kcal for a bug), then
    the shares (air / climbing / rolling / speeding up) and what it used. Until 0.32 it was
    sentences in a card ("~185 W on average while moving", "114 kJ of work — about 114 kcal
    burnt"), which read as a different kind of stat. **A meter's numbers are only in the
    grid above** — "Avg power (meter)" (`rideAvgPowerTile`, `meteredAvgWatts` over the
    moving time if ≥ half the moving points have a reading, else the plain mean) and "Max
    power (meter)"; the card's meter line, a second average of the same meter, is gone.
    **Too fast for anyone** (`kMaxHumanWatts` 1500 W): such intervals are left out
    (`tooFastSeconds`) **with the 4 each way** the speed averaging carried some of it into
    (a 3 s glitch at 126 km/h otherwise added 20 W to the best minute); a ride is
    `plausible` only with ≤ 20 % of its time too fast and an average ≤ 45 km/h
    (`kMaxRideAvgMps`), else the card says "a car or a train?".
    **Best efforts** (0.29.0, `RidePower.best`, `bestAverageWatts`): the best average over
    1, 5 and 20 min (`kBestEffortSeconds`, those that fit) over the **moving time**, like
    the average — a stop doesn't end an effort, coasting is 0 W, too-fast time isn't in
    it. Exact wherever the window falls (the energy is piecewise linear in the window's
    start, so the maximum is where its start or end meets a sample; two pointer passes,
    O(n)). Nothing shorter than a minute: over seconds the estimate is GPS noise; over a
    minute the speeding-up work is the kinetic energy's change between the window's ends
    and climbing's the height gained. **A meter's maximum** (`meteredMaxWatts`) is real:
    a "Max power (meter)" tile (`rideMaxPowerTile`) in the stats grid beside "Avg power
    (meter)". Replayed over the A33 backup's ~400 rides > 5 km
    (gravel, 75 + 12 kg, no weather): average median 189 W (one in ten < 139, > 235, max
    299); best 1 / 5 / 20 min medians 308 / 243 / 228 W, maxima 625 / 513 / 355 W (the
    513 is a real 5 min at 48 km/h on the flat — in still air, since the backup has no
    weather); only the car ride (80 km/h, 12 % too fast) flagged, the bike rides ≤ 7 %
    too fast. 4 ms warm for the largest (6186 points) on the dev PC, so it runs on the
    main thread, made again only when the points or (weather, rider, kind, bike kg)
    change. **Re-run such a replay after touching the ride estimate** — the descents'
    phantom climbs only showed on real sparse rides.
  * Tests: unit (`power_estimate_test`, `ride_power_test` incl. seeded speed jitter, a car,
    glitches over and under the limit, sparse fixes with jumping / noisy heights and a fast
    descent on them, best efforts — exact against a fine brute force, between sparse
    samples, a climb, a stop mid-effort; `live_power_test` — the wind's sign, the route's gradient first, the
    temperature; the kind/weight in `bike_settings_test`, the rider's in
    `app_settings_test`), widget (`power_info_sheet_test`, `ride_power_card_test`, the
    POWER group in `home_overlay_test`, the credit in `map_wind_test`, the dialogs in
    `settings_screen_test` / `bike_settings_screen_test`, the meter's Max power tile in
    `tracks_screen_test`) — mutation-checked (12 in 0.28.0, 13 more in 0.29.0, e.g. the
    10 m wind at the rider, the GPS gradient before the route's, the active bike for a past
    ride, no too-fast limit, windows only from a sample, stops counted, no height median,
    150 m however few fixes); GUI `integration_test/power_test.dart` (weights and a road
    bike set in Settings, POWER added in the editor, up 5 % into a 25 km/h easterly = the
    model's watts ±12, the sheet, down with it 0 W, the ride's card with its best minute). Seen on the emulator
    with the real API (Monaco: 415 W up 5 % at 25 km/h, 80 + 9 kg, road; the sheet; the
    card); not yet on a phone.

* **Gradient from the phone's motion sensors** (0.34.0; `lib/core/motion/` pure +
  unit-tested, `lib/features/motion/`). Asked for by the rider ("there's a built-in app
  'Wasserwaage', so why wouldn't it be possible to detect the gradient?") to make the power
  estimate better than the GPS heights' 1-2 % (~60 W at 25 km/h); the turned-round
  calibration was the rider's idea.
  * **Native `cycle/motion` EventChannel** (`MainActivity.kt` SensorManager
    `TYPE_ACCELEROMETER` + `TYPE_GYROSCOPE` at 20 ms; `MotionEvents` in `AppDelegate.swift`,
    Core Motion device motion at 50 Hz): one mean a second, `[timeMs, accelCount, ax, ay,
    az, gyroCount, gx, gy, gz]` in **Android's convention** (specific force in m/s², lying
    still face up = (0, 0, +9.81); iOS sends −(gravity + userAcceleration) × g; rad/s; device
    axes x right, y top, z out of the screen on both). Runs **only while Dart listens and
    the app is in the foreground** (onResume/onPause, didBecomeActive/willResignActive); no
    permission on either. No accelerometer → a stream error. `NativeMotionService` keeps
    **one** `receiveBroadcastStream` for every listener (a second would replace the native
    sink). iOS is unverified until tried on the iPhone; on Android check with
    `adb emu sensor set acceleration x:y:z` and `dumpsys sensorservice` (the listeners gone
    in the background).
  * **Calibration** (`MountCalibration.fromReadings`, per bike, **local prefs**
    `motion.calibrations`, not synced — each phone sits differently and has its own
    sensor): two still readings (`StillReading`: 3 s within 8 % of g, no turning) with the
    bike turned round between them, wheels on each other's spots. The floor's slope changes
    sign, the phone's tilt doesn't: up = their mean, floor slope = half the difference (any
    floor). Left = minus the phone's x edge square to up (portrait-locked app, phone facing
    the rider), forward = left × up. A roll or the bars turned a little is second order.
    Refused: a phone on its side (|x·up| > 0.7), moving, readings > 20 % apart. UI:
    `/bike-profiles/:id/mount` (`MountCalibrationScreen`), the bike settings' "Gradient from
    the phone" row (`MountCalibrationTile`, key `bikeMountTile`) under Power estimate.
    Recalibrating keeps the learned zero (σ doubled).
  * **Live** (`MotionTracker`, `motionTrackingProvider`, listened from `main()`; lazy: without
    a calibration for the active bike it touches nothing — not the foreground, recording or
    GPS — so plain unit tests that build POWER or the ride controller are unaffected; the
    ride controller hands it each fix, `addFix`). Forward force F = f·forward = speeding up +
    g·(slope + zero error). **Mounted check:** gravity > 35° from the bike's up for 3 s =
    out of the mount (reading null, the GPS/route gradient used), < 20° for 5 s = back; a
    second over 0.6-1.4 g or > 0.3 g sideways is skipped (a kerb). **Slope measured** = the
    mean F over 4 s less the speed's change over the same 4 s (the GPS speed lags ~1 s; a
    2 m/s² stop would read 20 %). **With a gyroscope** a complementary filter (gain 0.25/s)
    follows the pitch in between and learns the gyro's drift (PI, critically damped,
    ±0.02 rad/s). **The pitch is the rotation about the level axis**, not the bike's left
    axis: leaning into a bend tips the left axis, and yaw × sin(lean) read as 7 rad of
    pitch a minute; lean and turn rate are solved together (balanced: tan lean = v·r/g, 3
    rounds). Without a gyro a 3 s low-pass. Shown gradient whole %, 0.6 % hysteresis.
  * **The zero error** (rider squashing tyres/fork: up to ~1°, i.e. ~1.7 %): `OffsetFit` —
    the height the forces add up (∫F/g ds − Δv²/2g) drifts from the GPS heights by the
    zero per metre; least-squares slope over the distance, a separate intercept per run
    (a run ends with the phone out of its mount or a gap > 3 s), σ = 8 m / √Σ L²; only
    fixes ≥ 2 m/s, `isAccurateEnough`. Combined inverse-variance with the bike's learned zero
    (`combineOffsets`, never surer than 0.2 %); after each ride
    (`MountCalibrationsController.learn`, from the recording listener) it's kept — unless
    the bike was recalibrated meanwhile (`at` differs).
  * **GRADE tile** (0.35.0, `HomeTile.grade`, id `grade`; the rider couldn't find the
    gradient — the profiles are only offered by "+ row"): the value and its source small on
    the label line ("phone" / "route" / "GPS"), "—" when unknown; a tap opens the mount's
    set-up. `_watchGrade` in `home_overlay.dart` is the one place that picks the gradient
    shown, for the tile and the RIDE profile.
  * **Order: motion → route → GPS** for GRADE (tile and RIDE profile) and POWER
    (`PowerInputs.gradeSource`, the sheet names it). With motion, POWER's speeding up is
    F − g·sin(slope) at once (`PowerInputs.forwardMps2`), and POWER also recomputes on each
    motion second (before a ride at a steady speed the metrics don't change).
  * **Per point: `TrackPoints.motionForward`** (schema **v8**, idempotent add), raw F (no
    zero taken off) averaged over the seconds since the previous point (≤ 5), mm/s²
    rounded; null out of the mount / not set up. **Synced** as `RidePoint` field 9 (older
    apps read the first nine), kept by backup import. `ridePowerOf(motionForward:,
    motionPrior:)` → `rideMotionForces`: median of five then mean of five (a single-second
    step reads as a knock — fine for real rides, where speed changes take seconds), the
    zero fitted against the ride's median heights with the bike's learned zero as prior
    (only if calibrated before the ride); those intervals take slope = (F − the calmed GPS
    acceleration)/g. `RidePower.withMotion`/`motionOffset`; the card says "gradient from
    the phone's motion sensors (their zero checked against the GPS heights)".
  * Tests: unit (`mount_calibration_test` — axes, any floor, roll/bars, refusals, JSON,
    `StillReading`, `combineOffsets`; `motion_tracker_test` with `test/support/motion_sim.dart`
    (a phone at a tilt on a bike: hills, braking with a GPS second late, a leaning bend,
    gyro drift, tyre squash found against 3 m-noisy heights, out of / back in the mount, a
    kerb, gaps; `OffsetFit` runs); `ride_power_test` "motion sensors" (no heights, jumping
    heights, the zero fitted, out of the mount); `motion_providers_test` (no bike set up =
    no sensors, foreground/background, POWER from motion, points saved + the zero learned
    after a ride, recalibration, the store); the v8 migration, sync field, backup), widget
    (`mount_calibration_screen_test` — the flow, a jolt, refused readings, no sensors,
    remove, the bike settings' row; GRADE's order in `home_overlay_test`; the sheet; the
    ride card), GUI `integration_test/motion_test.dart` (calibrated in Settings with a fake
    sensor on a 3 % floor, a 6 % hill with height-less fixes: GRADE 6 and POWER = the
    model ±15, the sheet, out of the mount "—", back 6, the points' forces, the card). Not
    yet on a phone: check on the A33 (accelerometer + gyro, no barometer) and the iPhone.

## Known gotchas

* **Android lays out the first frame at zero size.** A width computed from a
  `LayoutBuilder` (e.g. `HomeOverlay._row`'s tile slots) then goes negative, and in a
  **debug** build the invalid-constraints assertion leaves the layout broken for the whole
  session: the bottom tiles never showed and long-press did nothing, with no error in
  logcat (only `flutter attach` showed "Another exception was thrown: …
  `!_debugDoingThisLayout`"). Widget tests always have a size, so they can't see it — clamp
  computed sizes, and look at a debug build on the emulator after layout changes.

* **`tester.pump()` doesn't run Riverpod's rebuilds.** A listened provider whose dependency
  changed is rebuilt on a zero-length `Timer` (Riverpod's default vsync in a bare
  `ProviderContainer`); in `testWidgets` a `pump()` without a duration only flushes
  microtasks, so the rebuild never happens — use `pump(Duration.zero)`. Also: drift work
  (the real `RecordingController`) inside `testWidgets`' fake clock can hang; stub the
  controller there (`keep_screen_on_test.dart`) or use a plain `test()`.

* **Riverpod 3 pauses what only a covered screen listens to.** A `ref.watch` from a widget
  under another route (TickerMode off — e.g. the home map while Settings is open) is paused,
  and so is every provider kept alive only by it, including its own `ref.listen`s: they
  catch up when the screen shows again. Found when a bike switched in Settings didn't reach
  the speed sensor until back on the map. Anything that must react while another screen is
  open is either listened from `main()`'s container (`container.listen`, never paused —
  `sensorSettingsSyncProvider`) or `ref.read` at the point of use (`RideController` reads
  the active bike's auto-pause per fix, `AutoStartController` its auto-start). A plain
  Dart stream subscription inside a paused provider keeps running; only its Riverpod
  watches/listens wait. `test/widget/bike_switch_while_covered_test.dart`
  covers it; tests using a bare `ProviderContainer` + `container.listen` can't see it.

* **`MapModel.dispose()` disposes its registered marker datastores.** Swapping the active map
  (manual/auto map selection, or a download replacing it) disposes the old `MapModel`, which
  disposes every `MarkerDatastore` registered to it via `MarkerDatastoreOverlay`. The map
  screen shares ONE datastore (track/location/route/ghost markers) across map swaps, so a naive
  `DefaultMarkerDatastore` gets torn down on the first swap → next render throws "used after
  disposed". The screen uses `_ScreenMarkerDatastore` (swallows the model's swap-time dispose;
  the screen disposes it for real in its own `dispose()`).
* **Map camera must start over the loaded map.** The home map's initial camera centres on the
  active map's **bounding-box centre** (`MapRenderService` returns a `LoadedMap{model, center}`),
  not a hard-coded location. A downloaded region map does NOT cover the Monaco demo coords, so
  centring there showed only blank/unloaded tiles (black on a cold start with no GPS). Re-centre
  whenever a *different* map loads (e.g. after a download swaps the active map), until a GPS fix
  takes over. A blank/black downloaded map is almost always a camera-outside-coverage bug, not a
  corrupt `.map` (the extractor is verified byte-identical to `unzip`).
* **Debug-only permissions hide release bugs.** Flutter auto-adds `INTERNET` to the
  *debug/profile* manifests for tooling, so networking "works" on the emulator/debug build but
  fails instantly on a release build if `INTERNET` isn't in `src/main/AndroidManifest.xml`. It
  is now declared there. Verify networking on a **release** APK (`flutter build apk --release`,
  `aapt dump permissions`), not just the debug build.
* **Tests don't catch startup hangs.** Widget/integration tests bypass real app launch, so a
  green suite is NOT proof the app runs. After adding a plugin/package or touching startup,
  boot the emulator and screenshot the app. Two packages broke launch despite green tests:
  `flutter_foreground_task` (main-thread ANR — since fixed and **re-added**, see the M4
  background-recording note above: the ANR was specifically from starting it *with* a
  callback/TaskHandler; starting it without one avoids the second-engine registration that
  caused the hang) and `dashboard` (first-frame hang, splash forever) — the latter was for
  the customisable dashboard, now **deferred**; build any editor from first-party widgets.
* **Toolchain upgrades move absolute memory numbers.** `map_download_memory_test` compared the
  test process's peak RSS with a fixed 300 MB; Flutter 3.50's bigger test engine pushed it to
  302 MB with nothing wrong. It now checks the growth during the extraction (< 240 MB for a
  320 MB payload — buffering adds ≥ 320 MB). Measure what the code adds, not the process.
* `MetricTile` reserves the widest value (`referenceValue`) so the speed/avg/etc. value does
  not resize when it gains a digit.
* **`file_picker` does not build here.** The project uses **AGP 9 + standalone Kotlin**
  (`android.builtInKotlin=false`). `file_picker` 11's Android `build.gradle` skips applying the
  Kotlin plugin when AGP ≥ 9 (assuming built-in Kotlin), so its `FilePickerPlugin.kt` never
  compiles → "cannot find symbol FilePickerPlugin". No project flag fixes both it and the
  plugins that unconditionally apply KGP (`wakelock_plus`, `package_info_plus`). M5 import is
  therefore folder-based via `path_provider`. Revisit a system picker only with a package that
  builds on AGP 9 (or vendor+patch its gradle).
* **GPS-follow map drift (fixed).** mapsforge_flutter 4.0.0 left the tiles frozen and jumping
  ~one tile at a time while the marker/track followed correctly. Vendored + patched at
  `third_party/mapsforge_flutter` (`dependency_overrides`); details in its `PATCH.md`. The
  patch only lives in `third_party/` — a `pub get` won't carry it via the cache copy.
* **Static screenshots can't verify motion.** The drift bug looked fine in stills but was
  obvious across video frames. For map-follow/animation, extract a frame *sequence*
  (`ffmpeg -ss`) and compare — byte-identical consecutive frames = frozen screen.
* **go_router eats file:// open intents.** With Flutter deep linking enabled (the default),
  opening a `.gpx` made go_router try to route the `file://…gpx` intent URI → "Page Not Found".
  We set `flutter_deeplinking_enabled=false` in the manifest and handle opened/shared GPX via
  the `cycle/incoming_gpx` MethodChannel instead. Re-enable deep linking only if you add real
  URL routes (and then exclude the file/content intents). **iOS needs the same switch:**
  `FlutterDeepLinkingEnabled` = false in `Info.plist` (missing until 0.5.5 → opening a GPX
  from Komoot showed "GoException: no routes for location: file:///private/var/mobile/…").
  Flutter's scene code (`FlutterSceneLifeCycle.mm`) deep-links every URL that no plugin
  claims in `openURLContexts`, and on a **cold start** it deep-links the connection options'
  URLs unless a plugin returns true from `willConnectTo`, which our plugins don't: only the
  first plugin that does gets the options, and the rest get nil. So the plist flag is what
  stops it on a cold start. `test/unit/deep_linking_disabled_test.dart` guards both flags.

## Versioning

[Semantic versioning](https://semver.org) (currently **0.x** = pre-1.0, active dev). The single
source of truth is `version:` in `pubspec.yaml` (`X.Y.Z+build`, where `+build` = Android
`versionCode`).

**Every build that gets installed on a phone (adb, sideloaded `.ipa`, CI artifact handed to the
user) is a release.** There are no "just a new build" installs of an unchanged version that
carry new features. For each one, decide the bump from the changes since the last version:

| Changes since the last version | Bump | Example |
| --- | --- | --- |
| Any new user-visible feature/capability (with or without fixes) | **MINOR**, PATCH → 0 | 0.2.3 → 0.3.0 |
| Only bug fixes / internal changes, no new feature | **PATCH** | 0.2.3 → 0.2.4 |
| Breaking change (incompatible data/sync format, removed feature) | pre-1.0: **MINOR**; from 1.0 on: **MAJOR** | 0.2.3 → 0.3.0 |
| Rebuild of the *same* code (e.g. re-signing, a reinstall) | build number only | 0.2.3+2050 → +2051 |

* The **build number increases on every build, always**, and is never reset (it's Android's
  `versionCode` — a lower one can't be installed over a higher one without uninstalling).
  `--split-per-abi` APKs add an ABI offset (arm64 = +2000, so `+2049` shows as `versionCode`
  4049 on the A33) — keep building the phones' APKs the same way, or a lower code won't install.
* Several commits can share one version **only if none of them was installed** in between.
  Once a version has been installed, the next installed build with new changes gets a new
  version number per the table above.
* A feature branch that adds a feature bumps MINOR on its first installed build; further
  fixes on the same branch before merge stay in that version (build number still increases).
  If `main` has meanwhile moved to a higher version, re-bump on merge.

On each release:
1. Set `version:` in `pubspec.yaml` (`X.Y.Z+build`, build = previous build + 1).
2. Move the `CHANGELOG.md` `[Unreleased]` items into a new dated `## [X.Y.Z] - YYYY-MM-DD`
   section and add its compare link at the bottom (`[Unreleased]` then compares from it).
3. Run `tool/fl python3 tool/gen_version.py` to regenerate `lib/core/app_version.dart` (shown in
   Settings → About; never hand-edit it).
4. **Commit before installing** — the release commit holds exactly the code that goes onto the
   phone, with the new version in `pubspec.yaml`. Never install from a dirty working tree:
   0.3.1 was, its fix got committed together with 0.3.2's, and so no commit (and no tag)
   matches what was installed.
5. Tag that commit with an annotated tag `vX.Y.Z` (`git tag -a vX.Y.Z -m "Radl X.Y.Z"`) and push
   the tag with the branch — the `CHANGELOG.md` compare links point at these tags. A release
   made on a feature branch is tagged there; the tag stays valid after a merge commit.
6. Install with **`tool/install`** (newest tag; `tool/install vX.Y.Z` for another, `--dry-run`
   to preview) on every connected phone. Android is built locally from the tag (CI has no
   release key, and an update signed with another key would need an uninstall) and checked for
   the release-key certificate before `adb install -r`; iPhones get the tag's CI `.ipa`
   (artifacts expire after 30 days — wait for CI to finish before installing a fresh tag).

**Always delete a feature branch once its PR is merged**, on GitHub and locally:
`gh pr merge <n> --merge --delete-branch` (or `git push origin --delete <branch>`), then
`git checkout main && git pull --ff-only && git branch -d <branch>` and
`git fetch --prune`. Nothing is lost: the merge commit keeps the branch's commits on `main`,
and release tags (`vX.Y.Z`) stay valid without the branch. Use `-d`, not `-D`, so git
refuses to drop a branch that isn't fully merged.

Keep `CHANGELOG.md` in [Keep a Changelog] form. History note: builds `0.1.0+2` … `0.1.0+2048`
added features while only the build number went up; they were rolled up into **0.2.0** (+2049).
Don't repeat that.

## Updating this file

This file shall be kept up-to-date automatically. Update the tech stack and milestone
progress sections as features land.
