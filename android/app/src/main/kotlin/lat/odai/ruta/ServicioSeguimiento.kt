package lat.odai.ruta

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Aviso fijo mientras la jornada está en ruta y la oficina activó el seguimiento en segundo plano: Android no detiene
 * la app ni la ubicación al salir de ella. Se apaga al cerrar la jornada. No lee la ubicación por su cuenta; solo
 * mantiene viva la app, que sigue mandando el recorrido como con la pantalla abierta.
 */
class ServicioSeguimiento : Service() {
    companion object {
        private const val CANAL = "jornada"
        private const val AVISO = 7201

        /** Prende el aviso. Devuelve false si Android no lo permitió (sin permiso de ubicación, por ejemplo). */
        fun prender(actividad: Activity): Boolean {
            val conUbicacion = ContextCompat.checkSelfPermission(actividad, Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(actividad, Manifest.permission.ACCESS_COARSE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED
            if (!conUbicacion) return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(actividad, Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                // Sin este permiso el servicio igual funciona; solo no se ve el aviso en la barra.
                ActivityCompat.requestPermissions(actividad, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7202)
            }
            return try {
                ContextCompat.startForegroundService(actividad, Intent(actividad, ServicioSeguimiento::class.java))
                true
            } catch (e: Exception) {
                false
            }
        }

        fun apagar(contexto: Context) {
            contexto.stopService(Intent(contexto, ServicioSeguimiento::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val gestor = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            gestor.createNotificationChannel(
                NotificationChannel(CANAL, "Jornada en ruta", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val abrir = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val aviso: Notification = NotificationCompat.Builder(this, CANAL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Jornada en ruta")
            .setContentText("Venta en Ruta comparte su ubicación con la oficina hasta cerrar la jornada.")
            .setOngoing(true)
            .setContentIntent(abrir)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
        try {
            ServiceCompat.startForeground(
                this, AVISO, aviso,
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
            )
        } catch (e: Exception) {
            stopSelf()
        }
        return START_NOT_STICKY
    }
}
