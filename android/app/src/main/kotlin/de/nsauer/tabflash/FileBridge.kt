package de.nsauer.tabflash

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Dateiauswahl über das Storage Access Framework (ACTION_OPEN_DOCUMENT).
 *
 * Liefert Name und Inhalt der gewählten Datei an Flutter. Keine Speicher-
 * berechtigung nötig. Das Parsen (HEX/BIN/ELF) passiert in Dart.
 */
class FileBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val REQUEST_PICK = 0x7AB1
        private const val MAX_BYTES = 16 * 1024 * 1024
    }

    private val methods = MethodChannel(messenger, "tabflash/files")
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null

    init {
        methods.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickFile" -> pickFile(result)
            else -> result.notImplemented()
        }
    }

    private fun pickFile(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "Dateiauswahl läuft bereits", null)
            return
        }
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK)
        } catch (e: Exception) {
            pending = null
            result.error("no_picker", "Keine Dateiauswahl verfügbar: ${e.message}", null)
        }
    }

    /** Aus MainActivity.onActivityResult. Liefert true, wenn behandelt. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null) // abgebrochen
            return true
        }
        io.execute {
            try {
                val name = displayName(uri)
                val bytes = activity.contentResolver.openInputStream(uri)?.use { input ->
                    val out = java.io.ByteArrayOutputStream()
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        if (out.size() > MAX_BYTES) {
                            throw IllegalStateException("Datei größer als 16 MB")
                        }
                    }
                    out.toByteArray()
                } ?: throw IllegalStateException("Datei lässt sich nicht öffnen")
                main.post { result.success(mapOf("name" to name, "bytes" to bytes)) }
            } catch (e: Exception) {
                main.post { result.error("read_failed", e.message ?: e.toString(), null) }
            }
        }
        return true
    }

    private fun displayName(uri: Uri): String {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c ->
                if (c.moveToFirst()) {
                    val i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (i >= 0) return c.getString(i) ?: "unbenannt"
                }
            }
        return uri.lastPathSegment ?: "unbenannt"
    }

    fun dispose() {
        methods.setMethodCallHandler(null)
        pending?.error("disposed", "App beendet", null)
        pending = null
        io.shutdown()
    }
}
