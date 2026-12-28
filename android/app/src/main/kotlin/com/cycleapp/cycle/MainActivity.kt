package com.cycleapp.cycle

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.OnNmeaMessageListener
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Native bridges (no plugins, to stay compatible with this project's AGP 9 +
 * standalone-Kotlin build):
 *  - `cycle/incoming_gpx`: a `.gpx` the app was opened with (ACTION_VIEW) or
 *    shared with (ACTION_SEND) — read and handed to Dart on demand.
 *  - `cycle/incoming_backup`: same idea for a `.sqlite` ride-database backup
 *    (e.g. opened from a cloud-storage app after "Share backup" on another
 *    phone) — binary, so bytes are handed over rather than decoded as text.
 *  - `cycle/incoming_oruxmaps`: same idea for an OruxMaps `oruxmapstracks.db`
 *    track database (opened/shared from a file manager, no PC/adb needed) —
 *    binary, handled like the backup channel above but kept separate so a
 *    `.db` file isn't mistaken for a `.sqlite` ride backup.
 *  - `cycle/share`: hands a local file to the OS share sheet (`ACTION_SEND`)
 *    via a `FileProvider` content Uri, so "Share backup" can target OneDrive/
 *    Drive/email/Bluetooth/etc. without Cycle doing any of that app's login.
 *  - `cycle/oauth`: open a browser URL (`openUrl`: Nextcloud login, OpenAndroMaps,
 *    the OSM credit). The name dates from the removed Strava OAuth flow.
 *  - `cycle/file_access`: check/request the "All files access" special
 *    permission (`MANAGE_EXTERNAL_STORAGE`), so a bulk OruxMaps
 *    `oruxmapstracks.db` import can read it straight from OruxMaps' own
 *    storage — Android 11+ otherwise blocks every other app, including file
 *    managers, from that path (see `OruxMapsImportService`'s doc comment).
 *  - `cycle/pick_document`: opens the system Storage Access Framework picker
 *    (`ACTION_OPEN_DOCUMENT`) and returns the picked file's name + a path to a
 *    cache-file copy (NOT the bytes themselves — see `onActivityResult`'s
 *    comment). Fallback for a manually-copied `oruxmapstracks.db` (e.g. pulled
 *    off OruxMaps' private folder via a PC/USB connection, since that folder
 *    is off-limits to every app including SAF itself on Android 11+) — no
 *    plugin, since `file_picker` doesn't build on this project's AGP 9 setup
 *    (see CLAUDE.md's Known gotchas).
 *  - `cycle/network` (EventChannel): an event whenever the phone gains a
 *    default network, the cue for ride sync to check whether its server is
 *    reachable now. Registered only while the activity is in the foreground —
 *    sync runs only while the app is open.
 *  - `cycle/motion` (EventChannel): the accelerometer and gyroscope, sampled
 *    ~50 times a second and sent as one mean a second (`MotionSample` in
 *    Dart: the motion-sensor gradient of a calibrated mount). Registered only
 *    while Dart listens and the activity is in the foreground.
 */
class MainActivity : FlutterActivity() {
    private val TAG = "CycleGpx"
    private val gpxChannel = "cycle/incoming_gpx"
    private val backupChannel = "cycle/incoming_backup"
    private val oruxmapsChannel = "cycle/incoming_oruxmaps"
    private val mapLinkChannel = "cycle/incoming_map"
    private val shareChannel = "cycle/share"
    private val oauthChannel = "cycle/oauth"
    private val hapticsChannel = "cycle/haptics"
    private val buttonsChannel = "cycle/hardware_buttons"
    private val fileAccessChannel = "cycle/file_access"
    private val pickDocumentChannel = "cycle/pick_document"
    private val PICK_DOCUMENT_REQUEST = 4201

    private var pendingName: String? = null
    private var pendingXml: String? = null
    private var pendingMapLink: String? = null
    private var pendingBackupName: String? = null
    private var pendingBackupBytes: ByteArray? = null
    private var pendingOruxName: String? = null
    private var pendingOruxPath: String? = null
    private var pendingPickResult: MethodChannel.Result? = null

    private var buttons: MethodChannel? = null
    private var buttonsEnabled = false

    // Continuous GPS: ONE held-open LocationManager.requestLocationUpdates (as
    // OruxMaps does), streamed to Dart over an EventChannel. geolocator's
    // getCurrentPosition cold-restarted the GPS on every poll (dumpsys:
    // mStarted=false → startNavigating each call), so it never held a lock and
    // often got no fix at all; getPositionStream never engaged the receiver on
    // this hardware. A raw LocationManager request keeps the GPS navigating.
    private val locationChannel = "cycle/location"
    private val locationControlChannel = "cycle/location_control"
    private var locationManager: LocationManager? = null
    private var locationListener: LocationListener? = null
    private var locationEvents: EventChannel.EventSink? = null

    // Height above sea level. Location.altitude is above the WGS84 ellipsoid
    // (about 48 m more than the map/summit figure in Bavaria). The chip's own
    // GGA sentence carries the height above mean sea level, so it is read
    // alongside the same request (no extra GPS work) and the latest one sent
    // with each fix; Dart matches it to the fix (SeaLevelAltitude).
    private var nmeaListener: OnNmeaMessageListener? = null
    private var lastGga: String? = null

    // The GPS request is held only while it has a consumer: Dart is listening
    // AND (the app is in the foreground OR a ride is recording). Leaving it
    // registered for the whole process lifetime kept the receiver navigating at
    // 1 Hz long after a ride ended — in the background, screen off, until
    // Android reclaimed the process — which is invisible to the per-ride
    // battery stat but very much visible in Android's per-app battery usage.
    // A backgrounded *recording* ride keeps it: the foreground service is alive
    // and every fix is a recorded track point.
    private var isForeground = true
    private var recordingActive = false

    private val networkChannel = "cycle/network"
    private var networkEvents: EventChannel.EventSink? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    // Motion sensors: sums since the last second's event.
    private val motionChannel = "cycle/motion"
    private var motionEvents: EventChannel.EventSink? = null
    private var motionListener: SensorEventListener? = null
    private val motionHandler = Handler(Looper.getMainLooper())
    private val accelSum = DoubleArray(3)
    private val gyroSum = DoubleArray(3)
    private var accelCount = 0
    private var gyroCount = 0
    private val motionTick = object : Runnable {
        override fun run() {
            sendMotion()
            motionHandler.postDelayed(this, 1000)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // OpenAndroMaps map install link (mf-V4-map://…), kept until Dart
        // collects it on resume; Dart validates it and asks before downloading.
        MethodChannel(messenger, mapLinkChannel).setMethodCallHandler { call, result ->
            if (call.method == "consumePending") {
                result.success(pendingMapLink)
                pendingMapLink = null
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, gpxChannel).setMethodCallHandler { call, result ->
            if (call.method == "consumePending") {
                val xml = pendingXml
                if (xml == null) {
                    result.success(null)
                } else {
                    val map = mapOf("name" to (pendingName ?: "Route"), "xml" to xml)
                    pendingName = null
                    pendingXml = null
                    result.success(map)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, backupChannel).setMethodCallHandler { call, result ->
            if (call.method == "consumePending") {
                val bytes = pendingBackupBytes
                if (bytes == null) {
                    result.success(null)
                } else {
                    val map = mapOf(
                        "name" to (pendingBackupName ?: "cycle_backup.sqlite"),
                        "bytes" to bytes,
                    )
                    pendingBackupName = null
                    pendingBackupBytes = null
                    result.success(map)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, oruxmapsChannel).setMethodCallHandler { call, result ->
            if (call.method == "consumePending") {
                val path = pendingOruxPath
                if (path == null) {
                    result.success(null)
                } else {
                    val map = mapOf(
                        "name" to (pendingOruxName ?: "oruxmapstracks.db"),
                        "path" to path,
                    )
                    pendingOruxName = null
                    pendingOruxPath = null
                    result.success(map)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, shareChannel).setMethodCallHandler { call, result ->
            if (call.method == "shareFile") {
                val path = call.arguments as? String
                if (path == null) {
                    result.error("bad_args", "path required", null)
                } else {
                    try {
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", File(path))
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "application/octet-stream"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(send, "Share backup"))
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("share_failed", e.message, null)
                    }
                }
            } else {
                result.notImplemented()
            }
        }

        buttons = MethodChannel(messenger, buttonsChannel)
        buttons!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "setEnabled" -> {
                    buttonsEnabled = call.arguments as? Boolean ?: false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Start/stop confirmation buzzes (`HapticsService` in Dart): `vibrate(n)`
        // = n distinct pulses, so start (1) / stop (2) / bike switch (3) can be
        // told apart by feel, e.g. through gloves on the handlebar.
        MethodChannel(messenger, hapticsChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "vibrate" -> {
                    vibratePulses((call.arguments as? Int) ?: 1)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, oauthChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "openUrl" -> {
                    val url = call.arguments as? String
                    if (url == null) {
                        result.error("bad_args", "url required", null)
                    } else {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("open_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, fileAccessChannel).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasAllFilesAccess" -> {
                    val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        Environment.isExternalStorageManager()
                    } else {
                        true // scoped storage didn't restrict Android/data before R
                    }
                    result.success(granted)
                }
                "requestAllFilesAccess" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName"),
                                )
                            )
                        } catch (e: Exception) {
                            // Some OEM ROMs don't resolve the per-app intent; fall back
                            // to the general "All files access" list.
                            try {
                                startActivity(
                                    Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                )
                            } catch (e2: Exception) {
                                result.error("request_failed", e2.message, null)
                                return@setMethodCallHandler
                            }
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, pickDocumentChannel).setMethodCallHandler { call, result ->
            if (call.method == "pickDocument") {
                pendingPickResult = result
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    @Suppress("DEPRECATION")
                    startActivityForResult(intent, PICK_DOCUMENT_REQUEST)
                } catch (e: Exception) {
                    pendingPickResult = null
                    result.error("pick_failed", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(messenger, "cycle/battery").setMethodCallHandler { call, result ->
            if (call.method == "getLevel") {
                val bm = getSystemService(android.content.Context.BATTERY_SERVICE)
                    as android.os.BatteryManager
                val level = bm.getIntProperty(
                    android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
                result.success(if (level in 0..100) level else null)
            } else {
                result.notImplemented()
            }
        }

        EventChannel(messenger, locationChannel).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    locationEvents = events
                    updateLocationUpdates()
                }

                override fun onCancel(arguments: Any?) {
                    locationEvents = null
                    updateLocationUpdates()
                }
            },
        )

        // Dart tells us when a ride is recording, so a backgrounded ride keeps
        // the GPS request while a backgrounded idle app drops it.
        MethodChannel(messenger, locationControlChannel).setMethodCallHandler { call, result ->
            if (call.method == "setRecordingActive") {
                recordingActive = call.arguments as? Boolean ?: false
                updateLocationUpdates()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        EventChannel(messenger, motionChannel).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    motionEvents = events
                    updateMotionSensors()
                }

                override fun onCancel(arguments: Any?) {
                    motionEvents = null
                    updateMotionSensors()
                }
            },
        )

        EventChannel(messenger, networkChannel).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    networkEvents = events
                    updateNetworkCallback()
                }

                override fun onCancel(arguments: Any?) {
                    networkEvents = null
                    updateNetworkCallback()
                }
            },
        )

        handleIntent(intent)
    }

    /// Network-change events for sync, only while Dart listens and the app is
    /// in the foreground. `onAvailable` also fires right after registering when
    /// a network is already up (Dart debounces).
    private fun updateNetworkCallback() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val wanted = networkEvents != null && isForeground
        if (wanted && networkCallback == null) {
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    runOnUiThread { networkEvents?.success("available") }
                }
            }
            try {
                cm.registerDefaultNetworkCallback(callback)
                networkCallback = callback
            } catch (e: Exception) {
                Log.w(TAG, "network callback failed: ${e.message}")
            }
        } else if (!wanted && networkCallback != null) {
            try {
                cm.unregisterNetworkCallback(networkCallback!!)
            } catch (_: Exception) {
            }
            networkCallback = null
        }
    }

    /// The motion sensors run only while Dart listens and the app is in the
    /// foreground. ~50 Hz (SENSOR_DELAY_GAME's 20 ms), summed on the main
    /// looper and sent as one mean a second: `[timeMs, accelCount, ax, ay,
    /// az, gyroCount, gx, gy, gz]` (m/s², rad/s, the phone's axes). No
    /// accelerometer: an error, so Dart knows there's nothing to wait for.
    private fun updateMotionSensors() {
        val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
        val wanted = motionEvents != null && isForeground
        if (wanted && motionListener == null) {
            val accel = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            if (accel == null) {
                motionEvents?.error("no_sensor", "no accelerometer", null)
                return
            }
            val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            val listener = object : SensorEventListener {
                override fun onSensorChanged(e: SensorEvent) {
                    val sum = when (e.sensor.type) {
                        Sensor.TYPE_ACCELEROMETER -> { accelCount++; accelSum }
                        Sensor.TYPE_GYROSCOPE -> { gyroCount++; gyroSum }
                        else -> return
                    }
                    sum[0] += e.values[0].toDouble()
                    sum[1] += e.values[1].toDouble()
                    sum[2] += e.values[2].toDouble()
                }

                override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) {}
            }
            resetMotionSums()
            sm.registerListener(listener, accel, 20000, motionHandler)
            if (gyro != null) sm.registerListener(listener, gyro, 20000, motionHandler)
            motionListener = listener
            motionHandler.postDelayed(motionTick, 1000)
        } else if (!wanted && motionListener != null) {
            sm.unregisterListener(motionListener)
            motionListener = null
            motionHandler.removeCallbacks(motionTick)
        }
    }

    private fun resetMotionSums() {
        accelSum.fill(0.0)
        gyroSum.fill(0.0)
        accelCount = 0
        gyroCount = 0
    }

    private fun sendMotion() {
        val events = motionEvents ?: return
        val a = accelCount.coerceAtLeast(1).toDouble()
        val g = gyroCount.coerceAtLeast(1).toDouble()
        events.success(listOf(
            System.currentTimeMillis(), accelCount,
            accelSum[0] / a, accelSum[1] / a, accelSum[2] / a,
            gyroCount, gyroSum[0] / g, gyroSum[1] / g, gyroSum[2] / g,
        ))
        resetMotionSums()
    }

    /// Registers or drops the GPS request to match the current state. The
    /// request itself is never cycled per fix — once registered it stays
    /// continuously open (the only thing that holds a lock on this hardware);
    /// this only starts/stops it on a foreground/background or recording
    /// transition.
    private fun updateLocationUpdates() {
        val events = locationEvents
        val wanted = events != null && (isForeground || recordingActive)
        if (wanted && locationListener == null) {
            startLocationUpdates(events!!)
        } else if (!wanted && locationListener != null) {
            stopLocationUpdates()
        }
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
        updateLocationUpdates()
        updateNetworkCallback()
        updateMotionSensors()
    }

    override fun onPause() {
        super.onPause()
        isForeground = false
        updateLocationUpdates()
        updateNetworkCallback()
        updateMotionSensors()
    }

    /// One continuous GPS request; every fix is streamed to Dart. Held open for
    /// as long as it has a consumer (see updateLocationUpdates), so the GPS
    /// stays navigating instead of cold-restarting per fix.
    private fun startLocationUpdates(events: EventChannel.EventSink) {
        val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        locationManager = lm
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                events.success(locationToMap(location))
            }

            // Required on older API levels; nothing to do.
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
        }
        locationListener = listener
        try {
            // Seed with the last known GPS fix so the map centres immediately.
            lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)?.let {
                events.success(locationToMap(it))
            }
            lm.requestLocationUpdates(
                LocationManager.GPS_PROVIDER,
                1000L, // ~1 Hz
                0f, // every fix, no distance filter
                listener,
                Looper.getMainLooper(),
            )
            addNmeaListener(lm)
        } catch (e: SecurityException) {
            events.error("PERMISSION", "Location permission not granted", null)
        }
    }

    private fun stopLocationUpdates() {
        locationListener?.let { locationManager?.removeUpdates(it) }
        locationListener = null
        nmeaListener?.let { locationManager?.removeNmeaListener(it) }
        nmeaListener = null
        lastGga = null
    }

    /// Reads the GGA sentences of the GPS request that is already running; it
    /// adds no request of its own.
    @Suppress("DEPRECATION")
    private fun addNmeaListener(lm: LocationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val nl = OnNmeaMessageListener { message, _ ->
            if (message.length > 6 && message.substring(3, 6) == "GGA") {
                lastGga = message.trim()
            }
        }
        nmeaListener = nl
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            lm.addNmeaListener(mainExecutor, nl)
        } else {
            lm.addNmeaListener(nl, Handler(Looper.getMainLooper()))
        }
    }

    private fun locationToMap(l: Location): Map<String, Any?> = mapOf(
        "latitude" to l.latitude,
        "longitude" to l.longitude,
        "timeMillis" to l.time,
        "speed" to if (l.hasSpeed()) l.speed.toDouble() else null,
        "altitude" to if (l.hasAltitude()) l.altitude else null,
        // Android 14+ may add the sea-level height itself.
        "mslAltitude" to if (Build.VERSION.SDK_INT >= 34 && l.hasMslAltitude()) {
            l.mslAltitudeMeters
        } else null,
        "gga" to lastGga,
        "accuracy" to if (l.hasAccuracy()) l.accuracy.toDouble() else null,
    )

    override fun onDestroy() {
        stopLocationUpdates()
        networkEvents = null
        updateNetworkCallback()
        motionEvents = null
        updateMotionSensors()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun vibratePulses(count: Int) {
        val n = count.coerceIn(1, 5)
        val vibrator: Vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
        if (!vibrator.hasVibrator()) return
        // [delay, on, off, on, ...]: 350 ms pulses, 250 ms apart.
        val timings = LongArray(n * 2) { i -> if (i == 0) 0L else if (i % 2 == 1) 350L else 250L }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(VibrationEffect.createWaveform(timings, -1))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(timings, -1)
        }
    }

    // When hardware-button control is enabled, the volume keys toggle recording
    // (start = up, stop = down) instead of changing the volume. Mounted on a
    // handlebar, the phone's physical buttons are the natural ride control.
    //
    // We intercept in dispatchKeyEvent, NOT onKeyDown: a FlutterActivity routes
    // key events through the FlutterView first, which consumes the volume keys
    // before they ever reach Activity.onKeyDown — so onKeyDown never fires and
    // the system changes the volume. dispatchKeyEvent is the activity's first
    // look at the event, before the view hierarchy / default volume handling.
    // We consume BOTH down and up (and ignore key-repeat) so the volume neither
    // changes nor shows its UI, and a long press toggles only once.
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (buttonsEnabled &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                val which =
                    if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down"
                Log.i(TAG, "volume key -> $which")
                buttons?.invokeMethod("onVolumeKey", which)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_DOCUMENT_REQUEST) return
        val result = pendingPickResult
        pendingPickResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
            return
        }
        try {
            val name = displayName(uri)
            // Stream straight to a cache file instead of returning bytes over the
            // MethodChannel: a oruxmapstracks.db can be 80+ MB, and marshalling
            // that as a single channel argument silently produced a truncated
            // (partial) copy on a real device — the import "succeeded" but only
            // covered the file's early portion (oldest rides), silently dropping
            // everything after. Handing back a path lets Dart read the file
            // directly with no size-limited transfer in between.
            val dest = File(cacheDir, "picked_${System.currentTimeMillis()}_$name")
            val copied = contentResolver.openInputStream(uri)?.use { input ->
                dest.outputStream().use { output -> input.copyTo(output) }
                true
            } ?: false
            if (!copied) {
                result?.success(null)
            } else {
                result?.success(mapOf("name" to name, "path" to dest.absolutePath))
            }
        } catch (e: Exception) {
            Log.w(TAG, "pickDocument failed to read $uri", e)
            result?.error("read_failed", e.message, null)
        }
    }

    private fun handleIntent(intent: Intent?) {
        intent ?: return
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            else -> null
        }
        uri ?: return

        // OpenAndroMaps install button — a link, not a file.
        if (uri.scheme.equals("mf-v4-map", ignoreCase = true)) {
            pendingMapLink = uri.toString()
            Log.i(TAG, "captured map install link")
            return
        }

        Log.i(TAG, "handleIntent action=${intent.action} uri=$uri")
        val name = displayName(uri)
        try {
            if (name.endsWith(".db", ignoreCase = true)) {
                // Stream straight to a cache file rather than reading into a
                // ByteArray for the MethodChannel: a shared OruxMaps
                // oruxmapstracks.db can be 80+ MB, and marshalling that as a
                // single channel argument silently truncated the copy on a
                // real device (see cycle/pick_document's onActivityResult
                // comment — same root cause, same fix).
                val dest = File(cacheDir, "incoming_${System.currentTimeMillis()}_$name")
                val copied = contentResolver.openInputStream(uri)?.use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                    true
                } ?: false
                if (copied) {
                    pendingOruxName = name
                    pendingOruxPath = dest.absolutePath
                    Log.i(TAG, "handleIntent copied oruxmaps db name=$name to ${dest.absolutePath}")
                }
                return
            }
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return
            if (name.endsWith(".sqlite", ignoreCase = true)) {
                pendingBackupName = name
                pendingBackupBytes = bytes
                Log.i(TAG, "handleIntent read ${bytes.size} bytes backup name=$name")
            } else {
                pendingXml = String(bytes, Charsets.UTF_8)
                pendingName = name.replace(Regex("\\.gpx$", RegexOption.IGNORE_CASE), "")
                Log.i(TAG, "handleIntent read ${bytes.size} bytes name=$pendingName")
            }
        } catch (e: Exception) {
            Log.w(TAG, "handleIntent failed to read $uri", e)
        }
    }

    /** Raw display name (with extension) — a content Uri's real filename, or the
     * last path segment for a file:// Uri. */
    private fun displayName(uri: Uri): String {
        var name = "file"
        if (uri.scheme == "content") {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && c.moveToFirst()) {
                    c.getString(idx)?.let { name = it }
                }
            }
        } else {
            uri.lastPathSegment?.let { name = it }
        }
        return name
    }
}
