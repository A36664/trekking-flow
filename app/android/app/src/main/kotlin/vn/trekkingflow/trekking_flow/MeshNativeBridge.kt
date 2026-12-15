package vn.trekkingflow.trekking_flow

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.WeakHashMap

/**
 * Engine-scoped native bridge (BLE mesh radio + Bluetooth state + loud alarms).
 *
 * Bound to the application context and to the cached FlutterEngine, NOT to MainActivity,
 * so scanning/advertising keeps working when the Activity is destroyed (user swipes the app
 * away from Recents, OEM kills the UI) while the location foreground service keeps the
 * process alive.
 */
class MeshNativeBridge private constructor(
    private val context: Context,
    messenger: BinaryMessenger,
) {
    companion object {
        private const val BLE_METHOD_CHANNEL = "vn.trekkingflow/ble_mesh"
        private const val BLE_RX_CHANNEL = "vn.trekkingflow/ble_mesh_rx"
        private const val BLE_STATE_CHANNEL = "vn.trekkingflow/ble_mesh_state"
        private const val ALARM_CHANNEL = "vn.trekkingflow/alarm"

        private const val MFG_PRIMARY = 0xCAFE
        private const val MFG_EXT = 0xCAFF
        private const val LEGACY_CHUNK_LIMIT = 24

        // iPhones cannot advertise Manufacturer Data: they expose GATT service 0xCAFE with
        // characteristic 0xCAFF (read + notify) holding their latest 23B/27B frame instead.
        private val MESH_SERVICE_UUID: UUID = UUID.fromString("0000CAFE-0000-1000-8000-00805F9B34FB")
        private val FRAME_CHAR_UUID: UUID = UUID.fromString("0000CAFF-0000-1000-8000-00805F9B34FB")
        private val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805F9B34FB")
        private const val MAX_GATT_PEERS = 6
        private const val GATT_RETRY_MS = 5000L

        private const val NOTIF_CHANNEL_SOS = "tf_sos_alarm_v1"
        private const val NOTIF_CHANNEL_WARN = "tf_warn_v1"

        private val bridges = WeakHashMap<FlutterEngine, MeshNativeBridge>()

        /** Registers channels once per engine; safe to call on every Activity attach. */
        fun attachOnce(engine: FlutterEngine, context: Context) {
            synchronized(bridges) {
                if (bridges.containsKey(engine)) return
                val bridge = MeshNativeBridge(context.applicationContext, engine.dartExecutor.binaryMessenger)
                bridges[engine] = bridge
                engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
                    override fun onPreEngineRestart() {}

                    override fun onEngineWillDestroy() {
                        bridge.dispose()
                        synchronized(bridges) { bridges.remove(engine) }
                    }
                })
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var rxSink: EventChannel.EventSink? = null
    private var stateSink: EventChannel.EventSink? = null
    private var activeScanCallback: ScanCallback? = null
    private var activeAdvertiseCallback: AdvertiseCallback? = null

    // GATT client links to iPhone peers (keyed by device address). Main-thread only.
    private val gattPeers = HashMap<String, BluetoothGatt>()
    private val gattLastAttempt = HashMap<String, Long>()
    private val lastRssiByAddress = HashMap<String, Int>()
    private val lastGattFrame = HashMap<String, ByteArray>()

    private val btStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            if (intent?.action != BluetoothAdapter.ACTION_STATE_CHANGED) return
            val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
            when (state) {
                BluetoothAdapter.STATE_ON -> emitAdapterState(true)
                BluetoothAdapter.STATE_TURNING_OFF, BluetoothAdapter.STATE_OFF -> {
                    // The OS silently drops scanners/advertisers when the radio goes down.
                    activeScanCallback = null
                    activeAdvertiseCallback = null
                    closeAllGattPeers()
                    emitAdapterState(false)
                }
            }
        }
    }

    init {
        EventChannel(messenger, BLE_RX_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                rxSink = events
            }

            override fun onCancel(arguments: Any?) {
                rxSink = null
            }
        })

        EventChannel(messenger, BLE_STATE_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                stateSink = events
                events?.success(mapOf("enabled" to isBluetoothEnabled()))
            }

            override fun onCancel(arguments: Any?) {
                stateSink = null
            }
        })

        MethodChannel(messenger, BLE_METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startScan" -> startBleScan(result)
                "stopScan" -> {
                    stopBleScan()
                    result.success(null)
                }
                "advertiseFrame" -> {
                    val bytes = call.argument<ByteArray>("frame")
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("ARG_ERROR", "Missing frame bytes", null)
                    } else {
                        startBleAdvertise(bytes, result)
                    }
                }
                "stopAdvertise" -> {
                    stopBleAdvertise()
                    result.success(null)
                }
                "isBluetoothEnabled" -> result.success(isBluetoothEnabled())
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, ALARM_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "raise" -> {
                    val id = call.argument<Int>("id") ?: 1
                    val title = call.argument<String>("title") ?: "Trekking Flow"
                    val body = call.argument<String>("body") ?: ""
                    val level = call.argument<String>("level") ?: "warn"
                    result.success(raiseAlarm(id, title, body, level == "sos"))
                }
                "cancel" -> {
                    val id = call.argument<Int>("id") ?: 1
                    NotificationManagerCompat.from(context).cancel(id)
                    result.success(null)
                }
                "cancelAll" -> {
                    NotificationManagerCompat.from(context).cancelAll()
                    result.success(null)
                }
                "notificationsEnabled" ->
                    result.success(NotificationManagerCompat.from(context).areNotificationsEnabled())
                else -> result.notImplemented()
            }
        }

        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        // ACTION_STATE_CHANGED is a protected system broadcast; exported flag only satisfies API 34 rules.
        ContextCompat.registerReceiver(context, btStateReceiver, filter, ContextCompat.RECEIVER_EXPORTED)
    }

    fun dispose() {
        stopBleScan()
        stopBleAdvertise()
        try {
            context.unregisterReceiver(btStateReceiver)
        } catch (_: IllegalArgumentException) {
        }
    }

    // ---------------------------------------------------------------------------------------
    // Bluetooth helpers
    // ---------------------------------------------------------------------------------------

    private fun bluetoothAdapter(): BluetoothAdapter? {
        val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return manager?.adapter
    }

    private fun isBluetoothEnabled(): Boolean = bluetoothAdapter()?.isEnabled == true

    private fun emitAdapterState(enabled: Boolean) {
        mainHandler.post { stateSink?.success(mapOf("enabled" to enabled)) }
    }

    private fun hasScanPermission(): Boolean {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Manifest.permission.BLUETOOTH_SCAN
        } else {
            Manifest.permission.ACCESS_FINE_LOCATION
        }
        return ContextCompat.checkSelfPermission(context, perm) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasAdvertisePermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(context, Manifest.permission.BLUETOOTH_ADVERTISE) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    @SuppressLint("MissingPermission")
    private fun startBleScan(result: MethodChannel.Result) {
        val adapter = bluetoothAdapter()
        if (adapter == null || !adapter.isEnabled) {
            result.error("BT_OFF", "Bluetooth is disabled or unavailable", null)
            return
        }
        if (!hasScanPermission()) {
            result.error("NO_PERM", "Missing BLUETOOTH_SCAN permission", null)
            return
        }
        val scanner: BluetoothLeScanner? = adapter.bluetoothLeScanner
        if (scanner == null) {
            result.error("NO_SCANNER", "BLE scanner unavailable", null)
            return
        }

        stopBleScan()

        // A ScanFilter is mandatory: Android pauses unfiltered scans while the screen is off.
        // Filter 1: Android peers (Manufacturer Data 0xCAFE). Filter 2: iPhone peers (service 0xCAFE).
        val filters = listOf(
            ScanFilter.Builder()
                .setManufacturerData(MFG_PRIMARY, byteArrayOf())
                .build(),
            ScanFilter.Builder()
                .setServiceUuid(ParcelUuid(MESH_SERVICE_UUID))
                .build(),
        )
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()

        val cb = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, scanResult: ScanResult) {
                val record = scanResult.scanRecord ?: return
                val part1 = record.getManufacturerSpecificData(MFG_PRIMARY)
                if (part1 != null) {
                    val part2 = record.getManufacturerSpecificData(MFG_EXT)
                    val fullFrame = if (part2 != null) part1 + part2 else part1
                    mainHandler.post {
                        rxSink?.success(mapOf("frame" to fullFrame, "rssi" to scanResult.rssi))
                    }
                    return
                }
                // No Manufacturer Data but our service UUID => an iPhone: read its frame over GATT.
                val hasService = record.serviceUuids?.contains(ParcelUuid(MESH_SERVICE_UUID)) == true
                val connectable = Build.VERSION.SDK_INT < Build.VERSION_CODES.O || scanResult.isConnectable
                if (hasService && connectable) {
                    val device = scanResult.device
                    val rssi = scanResult.rssi
                    mainHandler.post {
                        lastRssiByAddress[device.address] = rssi
                        connectGattPeer(device)
                    }
                }
            }

            override fun onScanFailed(errorCode: Int) {
                activeScanCallback = null
                mainHandler.post {
                    rxSink?.error("SCAN_FAILED", "BLE scan failed with code $errorCode", null)
                }
            }
        }

        activeScanCallback = cb
        try {
            scanner.startScan(filters, settings, cb)
            result.success(true)
        } catch (e: SecurityException) {
            activeScanCallback = null
            result.error("SEC_ERR", e.message, null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopBleScan() {
        closeAllGattPeers()
        val cb = activeScanCallback ?: return
        activeScanCallback = null
        try {
            bluetoothAdapter()?.bluetoothLeScanner?.stopScan(cb)
        } catch (_: SecurityException) {
        } catch (_: IllegalStateException) {
        }
    }

    @SuppressLint("MissingPermission")
    private fun startBleAdvertise(frame: ByteArray, result: MethodChannel.Result) {
        val adapter = bluetoothAdapter()
        if (adapter == null || !adapter.isEnabled) {
            result.error("BT_OFF", "Bluetooth is disabled or unavailable", null)
            return
        }
        if (!hasAdvertisePermission()) {
            result.error("NO_PERM", "Missing BLUETOOTH_ADVERTISE permission", null)
            return
        }
        val advertiser: BluetoothLeAdvertiser? = adapter.bluetoothLeAdvertiser
        if (advertiser == null) {
            result.error("NO_ADV", "BLE advertiser unavailable on this device", null)
            return
        }

        stopBleAdvertise()

        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(false)
            .setTimeout(0)
            .build()

        val part1End = minOf(LEGACY_CHUNK_LIMIT, frame.size)
        val part1 = frame.copyOfRange(0, part1End)
        val advData = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addManufacturerData(MFG_PRIMARY, part1)
            .build()

        // Scan response: service UUID 0xCAFE (lets iPhones find us with a background,
        // service-filtered scan) + the remaining bytes of a 27B alert frame (0xCAFF).
        // Size: 4B (16-bit UUID list) + up to 7B ext chunk, well under the 31B limit.
        val scanResp = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addServiceUuid(ParcelUuid(MESH_SERVICE_UUID))
            .apply {
                if (frame.size > LEGACY_CHUNK_LIMIT) {
                    addManufacturerData(MFG_EXT, frame.copyOfRange(LEGACY_CHUNK_LIMIT, frame.size))
                }
            }
            .build()

        var replied = false
        val cb = object : AdvertiseCallback() {
            override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                mainHandler.post {
                    if (!replied) {
                        replied = true
                        result.success(true)
                    }
                }
            }

            override fun onStartFailure(errorCode: Int) {
                mainHandler.post {
                    if (!replied) {
                        replied = true
                        result.error("ADV_FAIL", "BLE advertise failed with code $errorCode", null)
                    }
                }
            }
        }

        activeAdvertiseCallback = cb
        try {
            advertiser.startAdvertising(settings, advData, scanResp, cb)
        } catch (e: SecurityException) {
            activeAdvertiseCallback = null
            replied = true
            result.error("SEC_ERR", e.message, null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopBleAdvertise() {
        val cb = activeAdvertiseCallback ?: return
        activeAdvertiseCallback = null
        try {
            bluetoothAdapter()?.bluetoothLeAdvertiser?.stopAdvertising(cb)
        } catch (_: SecurityException) {
        } catch (_: IllegalStateException) {
        }
    }

    // ---------------------------------------------------------------------------------------
    // GATT client for iPhone peers (service 0xCAFE / characteristic 0xCAFF: read + notify)
    // ---------------------------------------------------------------------------------------

    private fun hasConnectPermission(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED
    }

    @SuppressLint("MissingPermission")
    private fun connectGattPeer(device: BluetoothDevice) {
        val address = device.address
        if (activeScanCallback == null || !hasConnectPermission()) return
        if (gattPeers.containsKey(address) || gattPeers.size >= MAX_GATT_PEERS) return
        val now = System.currentTimeMillis()
        val last = gattLastAttempt[address]
        if (last != null && now - last < GATT_RETRY_MS) return
        gattLastAttempt[address] = now

        try {
            val gatt = device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
            if (gatt != null) gattPeers[address] = gatt
        } catch (_: SecurityException) {
        }
    }

    @SuppressLint("MissingPermission")
    private fun closeAllGattPeers() {
        val peers = gattPeers.values.toList()
        gattPeers.clear()
        lastGattFrame.clear()
        for (gatt in peers) {
            try {
                gatt.disconnect()
                gatt.close()
            } catch (_: SecurityException) {
            }
        }
    }

    private fun emitGattFrame(gatt: BluetoothGatt, value: ByteArray?) {
        if (value == null || value.isEmpty()) return
        val address = gatt.device.address
        mainHandler.post {
            // Deduplicate: read + notify (and API-33 callback overloads) may deliver the same frame.
            if (lastGattFrame[address]?.contentEquals(value) == true) return@post
            lastGattFrame[address] = value
            val rssi = lastRssiByAddress[address] ?: -70
            rxSink?.success(mapOf("frame" to value, "rssi" to rssi))
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                try {
                    gatt.discoverServices()
                } catch (_: SecurityException) {
                }
                return
            }
            val address = gatt.device.address
            mainHandler.post {
                if (gattPeers[address] === gatt) gattPeers.remove(address)
                lastGattFrame.remove(address)
            }
            try {
                gatt.close()
            } catch (_: SecurityException) {
            }
        }

        @SuppressLint("MissingPermission")
        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val ch = gatt.getService(MESH_SERVICE_UUID)?.getCharacteristic(FRAME_CHAR_UUID)
            if (status != BluetoothGatt.GATT_SUCCESS || ch == null) {
                try {
                    gatt.disconnect()
                } catch (_: SecurityException) {
                }
                return
            }
            try {
                // GATT operations are serialized: enable notify first, read once the CCCD write lands.
                gatt.setCharacteristicNotification(ch, true)
                val cccd = ch.getDescriptor(CCCD_UUID)
                if (cccd == null) {
                    gatt.readCharacteristic(ch)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    gatt.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                } else {
                    @Suppress("DEPRECATION")
                    cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                    @Suppress("DEPRECATION")
                    gatt.writeDescriptor(cccd)
                }
            } catch (_: SecurityException) {
            }
        }

        @SuppressLint("MissingPermission")
        override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            val ch = gatt.getService(MESH_SERVICE_UUID)?.getCharacteristic(FRAME_CHAR_UUID) ?: return
            try {
                gatt.readCharacteristic(ch)
            } catch (_: SecurityException) {
            }
        }

        // API 33+ overloads
        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            if (status == BluetoothGatt.GATT_SUCCESS && characteristic.uuid == FRAME_CHAR_UUID) {
                emitGattFrame(gatt, value)
            }
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            if (characteristic.uuid == FRAME_CHAR_UUID) emitGattFrame(gatt, value)
        }

        // Pre-API-33 overloads
        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS && characteristic.uuid == FRAME_CHAR_UUID) {
                @Suppress("DEPRECATION")
                emitGattFrame(gatt, characteristic.value)
            }
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            if (characteristic.uuid == FRAME_CHAR_UUID) {
                @Suppress("DEPRECATION")
                emitGattFrame(gatt, characteristic.value)
            }
        }
    }

    // ---------------------------------------------------------------------------------------
    // Loud alarm notifications (SOS = insistent alarm sound + long vibration, works on lock screen)
    // ---------------------------------------------------------------------------------------

    private fun alarmAudioAttributes(): AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    private val sosVibration = longArrayOf(0, 900, 300, 900, 300, 900, 600)
    private val warnVibration = longArrayOf(0, 400, 200, 400)

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(NOTIF_CHANNEL_SOS) == null) {
            val sound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val ch = NotificationChannel(NOTIF_CHANNEL_SOS, "SOS khẩn cấp của đoàn", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Hú còi + rung mạnh khi có thành viên phát SOS / cần hỗ trợ"
                setSound(sound, alarmAudioAttributes())
                enableVibration(true)
                vibrationPattern = sosVibration
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(ch)
        }
        if (nm.getNotificationChannel(NOTIF_CHANNEL_WARN) == null) {
            val ch = NotificationChannel(NOTIF_CHANNEL_WARN, "Cảnh báo đội hình", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Tụt đoàn, lạc track, mất tín hiệu, Bluetooth bị tắt"
                enableVibration(true)
                vibrationPattern = warnVibration
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun raiseAlarm(id: Int, title: String, body: String, isSos: Boolean): Boolean {
        ensureChannels()

        val launch = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("alarmId", id)
        }
        val pending = PendingIntent.getActivity(
            context,
            id,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = NotificationCompat.Builder(context, if (isSos) NOTIF_CHANNEL_SOS else NOTIF_CHANNEL_WARN)
            .setSmallIcon(android.R.drawable.ic_dialog_alert)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setCategory(if (isSos) NotificationCompat.CATEGORY_ALARM else NotificationCompat.CATEGORY_STATUS)
            .setPriority(if (isSos) NotificationCompat.PRIORITY_MAX else NotificationCompat.PRIORITY_HIGH)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(pending)
            .setAutoCancel(!isSos)
            .setOngoing(isSos)
            .setOnlyAlertOnce(false)

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            // Pre-Oreo: sound/vibration are set per notification instead of per channel.
            @Suppress("DEPRECATION")
            if (isSos) {
                builder.setSound(
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
                    android.media.AudioManager.STREAM_ALARM,
                )
                builder.setVibrate(sosVibration)
            } else {
                builder.setDefaults(NotificationCompat.DEFAULT_SOUND)
                builder.setVibrate(warnVibration)
            }
        }

        val notification = builder.build()
        if (isSos) {
            // Repeat the alarm sound until the notification is opened or cancelled.
            notification.flags = notification.flags or Notification.FLAG_INSISTENT
        }

        val manager = NotificationManagerCompat.from(context)
        val canPost = manager.areNotificationsEnabled() &&
            (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED)
        if (canPost) {
            try {
                manager.notify(id, notification)
            } catch (_: SecurityException) {
            }
        }

        // Backup vibration in case notifications are blocked or the channel was muted by the user.
        vibrate(if (isSos) sosVibration else warnVibration)
        return canPost
    }

    private fun vibrate(pattern: LongArray) {
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator == null || !vibrator.hasVibrator()) return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                @Suppress("DEPRECATION")
                vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1), alarmAudioAttributes())
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(pattern, -1)
            }
        } catch (_: Exception) {
        }
    }
}
