package de.nsauer.tabflash

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Schlanke Anbindung an Androids UsbManager.
 *
 * Bewusst ohne Plugin: Wir brauchen beim XIAO MG24 die CMSIS-DAP- und die
 * CDC-Schnittstelle desselben Composite-Geräts getrennt. Es gibt genau eine
 * offene Verbindung; Interfaces werden einzeln beansprucht.
 *
 * Transfers laufen auf einem eigenen Thread, Ergebnisse gehen auf dem
 * Main-Thread an Flutter zurück.
 */
class UsbBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val ACTION_USB_PERMISSION = "de.nsauer.tabflash.USB_PERMISSION"
    }

    private val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val methods = MethodChannel(messenger, "tabflash/usb")
    private val events = EventChannel(messenger, "tabflash/usb_events")
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var connection: UsbDeviceConnection? = null
    private var openDevice: UsbDevice? = null
    private val claimed = mutableMapOf<Int, UsbInterface>()
    private val pendingPermission = mutableMapOf<String, MutableList<MethodChannel.Result>>()

    /** Gerät, mit dem die App per USB_DEVICE_ATTACHED gestartet wurde. */
    private var launchDevice: UsbDevice? = null

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context, intent: Intent) {
            val device = intent.usbDevice() ?: return
            when (intent.action) {
                ACTION_USB_PERMISSION -> {
                    val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                    pendingPermission.remove(device.deviceName)?.forEach { it.success(granted) }
                }
                UsbManager.ACTION_USB_DEVICE_ATTACHED -> emit("attached", device)
                UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                    if (openDevice?.deviceName == device.deviceName) closeConnection()
                    emit("detached", device)
                }
            }
        }
    }

    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
        val filter = IntentFilter().apply {
            addAction(ACTION_USB_PERMISSION)
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
    }

    fun dispose() {
        try {
            context.unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
        }
        closeConnection()
        io.shutdown()
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    /** Aus onCreate/onNewIntent der Activity. */
    fun handleIntent(intent: Intent?) {
        if (intent?.action == UsbManager.ACTION_USB_DEVICE_ATTACHED) {
            val device = intent.usbDevice() ?: return
            launchDevice = device
            emit("attached", device)
        }
    }

    // --- EventChannel ---------------------------------------------------------

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        eventSink = sink
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emit(event: String, device: UsbDevice) {
        val payload = mapOf("event" to event, "device" to describe(device))
        main.post { eventSink?.success(payload) }
    }

    // --- MethodChannel --------------------------------------------------------

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "listDevices" -> result.success(usbManager.deviceList.values.map { describe(it) })
                "launchDevice" -> result.success(launchDevice?.let { describe(it) })
                "requestPermission" -> requestPermission(call.argument<String>("device")!!, result)
                "open" -> open(call.argument<String>("device")!!, result)
                "close" -> {
                    closeConnection(); result.success(null)
                }
                "claimInterface" -> claimInterface(call.argument<Int>("interface")!!, result)
                "releaseInterface" -> releaseInterface(call.argument<Int>("interface")!!, result)
                "bulkOut" -> bulkOut(call, result)
                "bulkIn" -> bulkIn(call, result)
                "exchange" -> exchange(call, result)
                "exchangeBatch" -> exchangeBatch(call, result)
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("usb_error", e.message ?: e.toString(), null)
        }
    }

    private fun findDevice(name: String): UsbDevice =
        usbManager.deviceList[name] ?: throw IllegalStateException("Gerät $name nicht gefunden")

    private fun requestPermission(name: String, result: MethodChannel.Result) {
        val device = findDevice(name)
        if (usbManager.hasPermission(device)) {
            result.success(true)
            return
        }
        val waiting = pendingPermission.getOrPut(name) { mutableListOf() }
        waiting.add(result)
        if (waiting.size > 1) return
        val intent = Intent(ACTION_USB_PERMISSION).setPackage(context.packageName)
        // FLAG_MUTABLE ist nötig, weil das System die Extras einträgt;
        // ab Android 14 muss der Intent dafür explizit sein (setPackage).
        val flags = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        val pi = PendingIntent.getBroadcast(context, 0, intent, flags)
        usbManager.requestPermission(device, pi)
    }

    private fun open(name: String, result: MethodChannel.Result) {
        val device = findDevice(name)
        if (!usbManager.hasPermission(device)) {
            result.error("no_permission", "Keine USB-Berechtigung für $name", null)
            return
        }
        closeConnection()
        val conn = usbManager.openDevice(device)
        if (conn == null) {
            result.error("open_failed", "openDevice() lieferte null", null)
            return
        }
        connection = conn
        openDevice = device
        result.success(describe(device))
    }

    private fun closeConnection() {
        val conn = connection ?: return
        claimed.values.forEach { conn.releaseInterface(it) }
        claimed.clear()
        conn.close()
        connection = null
        openDevice = null
    }

    private fun requireConnection(): Pair<UsbDeviceConnection, UsbDevice> {
        val c = connection ?: throw IllegalStateException("Kein Gerät geöffnet")
        return c to openDevice!!
    }

    private fun claimInterface(number: Int, result: MethodChannel.Result) {
        val (conn, device) = requireConnection()
        val intf = (0 until device.interfaceCount)
            .map { device.getInterface(it) }
            .firstOrNull { it.id == number && it.alternateSetting == 0 }
            ?: throw IllegalArgumentException("Interface $number existiert nicht")
        val ok = conn.claimInterface(intf, true)
        if (ok) claimed[number] = intf
        result.success(ok)
    }

    private fun releaseInterface(number: Int, result: MethodChannel.Result) {
        val (conn, _) = requireConnection()
        val intf = claimed.remove(number)
        result.success(intf?.let { conn.releaseInterface(it) } ?: false)
    }

    private fun endpoint(address: Int): UsbEndpoint {
        for (intf in claimed.values) {
            for (i in 0 until intf.endpointCount) {
                val ep = intf.getEndpoint(i)
                if (ep.address == address) return ep
            }
        }
        throw IllegalArgumentException(
            "Endpunkt 0x${address.toString(16)} gehört zu keinem beanspruchten Interface",
        )
    }

    private fun runIo(result: MethodChannel.Result, block: () -> Any?) {
        io.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("usb_io", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun bulkOut(call: MethodCall, result: MethodChannel.Result) {
        val (conn, _) = requireConnection()
        val ep = endpoint(call.argument<Int>("endpoint")!!)
        val data = call.argument<ByteArray>("data")!!
        val timeout = call.argument<Int>("timeout") ?: 1000
        runIo(result) {
            val n = conn.bulkTransfer(ep, data, data.size, timeout)
            if (n < 0) throw RuntimeException("Bulk-OUT fehlgeschlagen (Timeout?)")
            n
        }
    }

    private fun bulkIn(call: MethodCall, result: MethodChannel.Result) {
        val (conn, _) = requireConnection()
        val ep = endpoint(call.argument<Int>("endpoint")!!)
        val length = call.argument<Int>("length")!!
        val timeout = call.argument<Int>("timeout") ?: 1000
        runIo(result) {
            val buf = ByteArray(length)
            val n = conn.bulkTransfer(ep, buf, length, timeout)
            if (n < 0) throw RuntimeException("Bulk-IN fehlgeschlagen (Timeout?)")
            buf.copyOf(n)
        }
    }

    /** OUT-Paket senden und direkt die Antwort lesen: ein Kanal-Roundtrip. */
    private fun exchange(call: MethodCall, result: MethodChannel.Result) {
        val (conn, _) = requireConnection()
        val out = endpoint(call.argument<Int>("out")!!)
        val inp = endpoint(call.argument<Int>("in")!!)
        val data = call.argument<ByteArray>("data")!!
        val length = call.argument<Int>("length")!!
        val timeout = call.argument<Int>("timeout") ?: 1000
        runIo(result) {
            val sent = conn.bulkTransfer(out, data, data.size, timeout)
            if (sent < 0) throw RuntimeException("Bulk-OUT fehlgeschlagen (Timeout?)")
            val buf = ByteArray(length)
            val n = conn.bulkTransfer(inp, buf, length, timeout)
            if (n < 0) throw RuntimeException("Keine Antwort auf Bulk-IN (Timeout)")
            buf.copyOf(n)
        }
    }

    /**
     * Mehrere OUT-Pakete senden und alle Antworten lesen, in einem Aufruf.
     * Mit window > 1 sind bis zu window Pakete gleichzeitig unterwegs
     * (CMSIS-DAP "Packet Count"). Die Reihenfolge der Antworten bleibt
     * erhalten. Bei einem Fehler werden ausstehende Antworten verworfen,
     * damit die nächste Anfrage nicht eine alte Antwort liest.
     */
    private fun exchangeBatch(call: MethodCall, result: MethodChannel.Result) {
        val (conn, _) = requireConnection()
        val out = endpoint(call.argument<Int>("out")!!)
        val inp = endpoint(call.argument<Int>("in")!!)
        val packets = call.argument<List<ByteArray>>("packets")!!
        val length = call.argument<Int>("length")!!
        val window = (call.argument<Int>("window") ?: 1).coerceAtLeast(1)
        val timeout = call.argument<Int>("timeout") ?: 1000
        runIo(result) {
            val responses = ArrayList<ByteArray>(packets.size)
            var sent = 0
            val buf = ByteArray(length)
            try {
                while (responses.size < packets.size) {
                    while (sent < packets.size && sent - responses.size < window) {
                        val p = packets[sent]
                        if (conn.bulkTransfer(out, p, p.size, timeout) < 0) {
                            throw RuntimeException("Bulk-OUT fehlgeschlagen bei Paket $sent")
                        }
                        sent++
                    }
                    val n = conn.bulkTransfer(inp, buf, length, timeout)
                    if (n < 0) {
                        throw RuntimeException("Keine Antwort auf Paket ${responses.size} (Timeout)")
                    }
                    responses.add(buf.copyOf(n))
                }
            } catch (e: RuntimeException) {
                repeat(sent - responses.size) { conn.bulkTransfer(inp, buf, length, 100) }
                throw e
            }
            responses
        }
    }

    // --- Beschreibung für Flutter ---------------------------------------------

    private fun describe(device: UsbDevice): Map<String, Any?> {
        val hasPermission = usbManager.hasPermission(device)
        val serial = if (hasPermission) {
            try {
                device.serialNumber
            } catch (_: SecurityException) {
                null
            }
        } else {
            null
        }
        return mapOf(
            "deviceName" to device.deviceName,
            "vendorId" to device.vendorId,
            "productId" to device.productId,
            "manufacturerName" to device.manufacturerName,
            "productName" to device.productName,
            "serialNumber" to serial,
            "version" to device.version,
            "hasPermission" to hasPermission,
            "interfaces" to (0 until device.interfaceCount).map { describe(device.getInterface(it)) },
        )
    }

    private fun describe(intf: UsbInterface): Map<String, Any?> = mapOf(
        "id" to intf.id,
        "alternateSetting" to intf.alternateSetting,
        "name" to intf.name,
        "interfaceClass" to intf.interfaceClass,
        "interfaceSubclass" to intf.interfaceSubclass,
        "interfaceProtocol" to intf.interfaceProtocol,
        "endpoints" to (0 until intf.endpointCount).map { i ->
            val ep = intf.getEndpoint(i)
            mapOf(
                "address" to ep.address,
                "direction" to if (ep.direction == UsbConstants.USB_DIR_IN) "in" else "out",
                "type" to when (ep.type) {
                    UsbConstants.USB_ENDPOINT_XFER_BULK -> "bulk"
                    UsbConstants.USB_ENDPOINT_XFER_INT -> "interrupt"
                    UsbConstants.USB_ENDPOINT_XFER_ISOC -> "iso"
                    else -> "control"
                },
                "maxPacketSize" to ep.maxPacketSize,
                "interval" to ep.interval,
            )
        },
    )
}

@Suppress("DEPRECATION")
private fun Intent.usbDevice(): UsbDevice? =
    if (Build.VERSION.SDK_INT >= 33) {
        getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
    } else {
        getParcelableExtra(UsbManager.EXTRA_DEVICE)
    }
