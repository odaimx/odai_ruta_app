package lat.odai.ruta

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.TimeZone
import java.util.UUID

/**
 * Actualizar la app desde la misma app (Flutter descarga el APK y aquí se abre el instalador de Android), y el
 * ticket: zona horaria del celular, impresora térmica Bluetooth y compartir el PDF por WhatsApp.
 */
class MainActivity : FlutterActivity() {
    private val permisoBluetooth = 7101
    private var esperandoPermiso: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lat.odai.ruta/ticket").setMethodCallHandler { llamada, resultado ->
            when (llamada.method) {
                "zona" -> resultado.success(TimeZone.getDefault().id)
                "impresoras" -> {
                    if (faltaPermisoBluetooth()) {
                        // Android 12 o mayor pregunta una vez; al contestar se responde la lista (o el error).
                        esperandoPermiso?.error("permiso", "Se canceló la petición anterior", null)
                        esperandoPermiso = resultado
                        requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), permisoBluetooth)
                    } else {
                        impresoras(resultado)
                    }
                }
                "imprimir" -> {
                    val direccion = llamada.argument<String>("direccion")
                    val bytes = llamada.argument<ByteArray>("bytes")
                    if (direccion == null || bytes == null) {
                        resultado.error("datos", "Falta la impresora o el ticket", null)
                    } else if (faltaPermisoBluetooth()) {
                        resultado.error("permiso", "Permita a Venta en Ruta usar el Bluetooth (dispositivos cercanos) y vuelva a elegir la impresora.", null)
                    } else {
                        imprimir(direccion, bytes, resultado)
                    }
                }
                "compartir" -> {
                    val nombre = llamada.argument<String>("nombre") ?: "ticket.pdf"
                    val pdf = llamada.argument<ByteArray>("pdf")
                    if (pdf == null) {
                        resultado.error("datos", "Falta el PDF", null)
                    } else {
                        compartir(nombre, pdf, llamada.argument<Boolean>("whatsapp") ?: true, resultado)
                    }
                }
                "compartir_texto" -> {
                    val texto = llamada.argument<String>("texto") ?: ""
                    compartirTexto(texto, llamada.argument<Boolean>("whatsapp") ?: true, resultado)
                }
                "bateria" -> {
                    val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                    val nivel = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
                    resultado.success(if (nivel in 0..100) nivel / 100.0 else -1.0)
                }
                "segundo_plano" -> {
                    if (llamada.argument<Boolean>("prender") == true) {
                        resultado.success(ServicioSeguimiento.prender(this))
                    } else {
                        ServicioSeguimiento.apagar(this)
                        resultado.success(false)
                    }
                }
                else -> resultado.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lat.odai.ruta/actualizar").setMethodCallHandler { llamada, resultado ->
            when (llamada.method) {
                "carpeta" -> {
                    val carpeta = File(cacheDir, "actualizacion")
                    carpeta.mkdirs()
                    resultado.success(carpeta.absolutePath)
                }
                "instalar" -> {
                    val ruta = llamada.argument<String>("ruta")
                    if (ruta == null) {
                        resultado.error("datos", "Falta el archivo", null)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                        // Android pide permitir "instalar apps de esta fuente" una sola vez.
                        startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                        resultado.success("permiso")
                    } else {
                        val uri = FileProvider.getUriForFile(this, "$packageName.actualizacion", File(ruta))
                        val intento = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intento)
                        resultado.success("ok")
                    }
                }
                "abrir" -> {
                    // Abre una página (por ejemplo www.odai.lat) en el navegador del celular.
                    val url = llamada.argument<String>("url")
                    if (url == null || !url.startsWith("https://")) {
                        resultado.error("datos", "Dirección no válida", null)
                    } else {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            resultado.success("ok")
                        } catch (e: android.content.ActivityNotFoundException) {
                            resultado.error("sin_navegador", "No hay navegador en el celular", null)
                        }
                    }
                }
                else -> resultado.notImplemented()
            }
        }
    }

    private fun faltaPermisoBluetooth(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED

    private fun adaptador(): BluetoothAdapter? =
        (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != permisoBluetooth) return
        val resultado = esperandoPermiso ?: return
        esperandoPermiso = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            impresoras(resultado)
        } else {
            resultado.error("permiso", "Sin permiso de Bluetooth no se puede imprimir. Permítalo en Ajustes › Apps › Venta en Ruta › Permisos (dispositivos cercanos).", null)
        }
    }

    private fun impresoras(resultado: MethodChannel.Result) {
        val bt = adaptador()
        if (bt == null) {
            resultado.error("bluetooth", "Este celular no tiene Bluetooth.", null)
            return
        }
        if (!bt.isEnabled) {
            resultado.error("bluetooth", "Prenda el Bluetooth del celular y vuelva a intentar.", null)
            return
        }
        try {
            val lista = bt.bondedDevices.map { mapOf("nombre" to (it.name ?: it.address), "direccion" to it.address) }
            resultado.success(lista.sortedBy { (it["nombre"] ?: "").lowercase() })
        } catch (e: SecurityException) {
            resultado.error("permiso", "Permita a Venta en Ruta usar el Bluetooth (dispositivos cercanos).", null)
        }
    }

    /** Puerto serie Bluetooth (SPP): el que usan las impresoras térmicas portátiles. */
    private val spp: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")

    private fun imprimir(direccion: String, bytes: ByteArray, resultado: MethodChannel.Result) {
        Thread {
            var socket: BluetoothSocket? = null
            try {
                val bt = adaptador() ?: throw IOException("sin bluetooth")
                if (!bt.isEnabled) {
                    runOnUiThread { resultado.error("bluetooth", "Prenda el Bluetooth del celular y vuelva a intentar.", null) }
                    return@Thread
                }
                try {
                    bt.cancelDiscovery()
                } catch (e: SecurityException) {
                    // Android 12 o mayor pide otro permiso para esto; no hace falta para imprimir.
                }
                val equipo = bt.getRemoteDevice(direccion)
                socket = try {
                    equipo.createRfcommSocketToServiceRecord(spp).also { it.connect() }
                } catch (e: IOException) {
                    // Algunas impresoras solo aceptan la conexión sin cifrar.
                    equipo.createInsecureRfcommSocketToServiceRecord(spp).also { it.connect() }
                }
                val salida = socket.outputStream
                salida.write(bytes)
                salida.flush()
                // Deja que la impresora reciba todo antes de cortar la conexión.
                Thread.sleep(300L + bytes.size / 8)
                runOnUiThread { resultado.success("ok") }
            } catch (e: SecurityException) {
                runOnUiThread { resultado.error("permiso", "Permita a Venta en Ruta usar el Bluetooth (dispositivos cercanos).", null) }
            } catch (e: Exception) {
                runOnUiThread { resultado.error("impresora", "No se pudo imprimir. Revise que la impresora esté prendida, con papel y cerca del celular.", null) }
            } finally {
                try {
                    socket?.close()
                } catch (e: IOException) {
                }
            }
        }.start()
    }

    private fun compartir(nombre: String, pdf: ByteArray, whatsapp: Boolean, resultado: MethodChannel.Result) {
        try {
            val carpeta = File(cacheDir, "tickets")
            carpeta.mkdirs()
            // Solo el último ticket se queda en el celular.
            carpeta.listFiles()?.forEach { it.delete() }
            val limpio = nombre.replace(Regex("[^A-Za-z0-9._-]"), "_").ifEmpty { "ticket.pdf" }
            val archivo = File(carpeta, if (limpio.endsWith(".pdf")) limpio else "$limpio.pdf")
            archivo.writeBytes(pdf)
            val uri = FileProvider.getUriForFile(this, "$packageName.actualizacion", archivo)
            val intento = Intent(Intent.ACTION_SEND).apply {
                type = "application/pdf"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            if (whatsapp) {
                for (paquete in listOf("com.whatsapp", "com.whatsapp.w4b")) {
                    val directo = Intent(intento).setPackage(paquete)
                    if (directo.resolveActivity(packageManager) != null) {
                        startActivity(directo)
                        resultado.success("ok")
                        return
                    }
                }
            }
            startActivity(Intent.createChooser(intento, "Compartir ticket"))
            resultado.success("ok")
        } catch (e: Exception) {
            resultado.error("compartir", "No se pudo compartir el ticket.", null)
        }
    }

    private fun compartirTexto(texto: String, whatsapp: Boolean, resultado: MethodChannel.Result) {
        try {
            val intento = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, texto)
            }
            if (whatsapp) {
                for (paquete in listOf("com.whatsapp", "com.whatsapp.w4b")) {
                    val directo = Intent(intento).setPackage(paquete)
                    if (directo.resolveActivity(packageManager) != null) {
                        startActivity(directo)
                        resultado.success("ok")
                        return
                    }
                }
            }
            startActivity(Intent.createChooser(intento, "Compartir ticket"))
            resultado.success("ok")
        } catch (e: Exception) {
            resultado.error("compartir", "No se pudo compartir el ticket.", null)
        }
    }
}
