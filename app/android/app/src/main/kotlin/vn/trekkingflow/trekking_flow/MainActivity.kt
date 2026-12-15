package vn.trekkingflow.trekking_flow

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val ENGINE_ID = "trekking_flow_main_engine"
        private const val FILE_IO_CHANNEL = "vn.trekkingflow/file_io"
        private const val REQ_PICK_FILE = 4107
        private const val REQ_EXPORT_FILE = 4108
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var fileIoChannel: MethodChannel? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingTargetDir: String? = null
    private var pendingExportResult: MethodChannel.Result? = null
    private var pendingExportSource: String? = null

    /**
     * Keep ONE FlutterEngine for the whole process. When the Activity is destroyed (swiped away
     * from Recents, killed by OEM to save RAM) the Dart isolate — and with it BleTransport, alarms
     * and the trip state — keeps running as long as the location foreground service holds the
     * process. Re-opening the app re-attaches to the same engine.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }
        val engine = FlutterEngine(context.applicationContext)
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // BLE radio, Bluetooth state & alarms live with the engine, not with this Activity.
        MeshNativeBridge.attachOnce(flutterEngine, applicationContext)

        // File picker / export need an Activity: re-bound on every attach.
        fileIoChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILE_IO_CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickAndCopyFile" -> {
                        val targetDir = call.argument<String>("targetDir")
                        if (targetDir.isNullOrBlank()) {
                            result.error("ARG_ERROR", "Missing targetDir", null)
                            return@setMethodCallHandler
                        }
                        if (pendingPickResult != null) {
                            result.error("BUSY", "File picker already open", null)
                            return@setMethodCallHandler
                        }
                        pendingPickResult = result
                        pendingTargetDir = targetDir
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_FILE)
                    }
                    "exportFile" -> {
                        val sourcePath = call.argument<String>("sourcePath")
                        val suggestedName = call.argument<String>("suggestedName") ?: "trekking-flow-log.json"
                        val mime = call.argument<String>("mimeType") ?: "application/json"
                        if (sourcePath.isNullOrBlank() || !File(sourcePath).exists()) {
                            result.error("ARG_ERROR", "Missing or invalid sourcePath", null)
                            return@setMethodCallHandler
                        }
                        if (pendingExportResult != null) {
                            result.error("BUSY", "Export dialog already open", null)
                            return@setMethodCallHandler
                        }
                        pendingExportResult = result
                        pendingExportSource = sourcePath
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mime
                            putExtra(Intent.EXTRA_TITLE, suggestedName)
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_EXPORT_FILE)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // Drop the Activity-bound handler so the cached engine does not leak this Activity.
        fileIoChannel?.setMethodCallHandler(null)
        fileIoChannel = null
        pendingPickResult?.success(null)
        pendingPickResult = null
        pendingExportResult?.success(null)
        pendingExportResult = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun resolveDisplayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    val name = cursor.getString(idx)
                    if (!name.isNullOrBlank()) return name
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "imported_${System.currentTimeMillis()}"
    }

    @Deprecated("Handled for FlutterActivity compatibility")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_PICK_FILE -> handlePickResult(resultCode, data)
            REQ_EXPORT_FILE -> handleExportResult(resultCode, data)
        }
    }

    private fun handlePickResult(resultCode: Int, data: Intent?) {
        val callback = pendingPickResult
        val targetDir = pendingTargetDir
        pendingPickResult = null
        pendingTargetDir = null
        if (callback == null) return

        if (resultCode != Activity.RESULT_OK || data?.data == null || targetDir == null) {
            callback.success(null)
            return
        }

        val uri = data.data!!
        Thread {
            try {
                val name = resolveDisplayName(uri)
                val outDir = File(targetDir).apply { mkdirs() }
                val outFile = File(outDir, name)
                var totalBytes = 0L
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(outFile).use { output ->
                        totalBytes = input.copyTo(output)
                    }
                } ?: throw IllegalStateException("Cannot open file stream")
                mainHandler.post {
                    callback.success(
                        mapOf(
                            "name" to name,
                            "path" to outFile.absolutePath,
                            "size" to totalBytes
                        )
                    )
                }
            } catch (e: Exception) {
                mainHandler.post { callback.error("IO_ERR", e.message, null) }
            }
        }.start()
    }

    private fun handleExportResult(resultCode: Int, data: Intent?) {
        val callback = pendingExportResult
        val source = pendingExportSource
        pendingExportResult = null
        pendingExportSource = null
        if (callback == null) return

        if (resultCode != Activity.RESULT_OK || data?.data == null || source == null) {
            callback.success(null)
            return
        }

        val uri = data.data!!
        Thread {
            try {
                contentResolver.openOutputStream(uri, "w")?.use { output ->
                    FileInputStream(source).use { input -> input.copyTo(output) }
                } ?: throw IllegalStateException("Cannot open export destination")
                val name = resolveDisplayName(uri)
                mainHandler.post { callback.success(mapOf("uri" to uri.toString(), "name" to name)) }
            } catch (e: Exception) {
                mainHandler.post { callback.error("IO_ERR", e.message, null) }
            }
        }.start()
    }
}
