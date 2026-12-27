package com.example.trainy

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.*
import android.os.*
import android.util.AtomicFile
import org.json.*
import java.io.File

class CardioService : Service(), LocationListener {
    private val handler = Handler(Looper.getMainLooper())
    private var engine: CardioEngine? = null
    private var speech: CardioSpeech? = null
    private var pendingSpeech: JSONObject? = null
    private var lastPersist = 0L
    private var wakeLock: PowerManager.WakeLock? = null
    private val locations get() = getSystemService(LOCATION_SERVICE) as LocationManager
    private val ticker = object : Runnable {
        override fun run() {
            val e = engine ?: return
            e.tick(SystemClock.elapsedRealtime() / 1000.0)
            current = e.state
            if (SystemClock.elapsedRealtime() - lastPersist >= 1000) persist()
            if (e.state.optString("status") == "completed") { persist(); handler.postDelayed({ stopSelf() }, 10000); return }
            handler.postDelayed(this, 500)
        }
    }
    override fun onCreate() {
        super.onCreate(); instance = this
        wakeLock = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "trainy:cardio").apply { acquire(12 * 60 * 60 * 1000L) }
    }

    private fun prepareSpeech(state: JSONObject) {
        closeSpeech()
        state.remove("audioUnavailable")
        if (!state.optBoolean("audioEnabled", true)) return
        val player = CardioSpeech(this) { state.put("audioUnavailable", true) }
        speech = player
        player.prepare(state.optString("locale", "en")) { ready ->
            if (speech !== player || engine?.state !== state) return@prepare
            val pending = pendingSpeech
            pendingSpeech = null
            if (!ready) state.put("audioUnavailable", true)
            else if (pending != null) deliver(pending)
        }
    }

    private fun closeSpeech() {
        pendingSpeech = null
        val player = speech
        speech = null
        player?.close()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(NotificationChannel("cardio", "Trainy", NotificationManager.IMPORTANCE_LOW))
        val launch = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = Notification.Builder(this, "cardio")
        val raw = intent?.getStringExtra("snapshot")
        val initial = if (raw != null) JSONObject(raw) else read(this)
        if (initial == null || initial.optString("status") == "completed") { stopSelf(); return START_NOT_STICKY }
        val notification = builder.setContentTitle("Trainy").setContentText(initial.optString("name", "Trainy"))
            .setSmallIcon(android.R.drawable.ic_media_play).setContentIntent(launch).setOngoing(true).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(4701, notification, if (initial.optBoolean("indoor")) ServiceInfo.FOREGROUND_SERVICE_TYPE_HEALTH else ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        else if (Build.VERSION.SDK_INT >= 29 && !initial.optBoolean("indoor")) startForeground(4701, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        else startForeground(4701, notification)
        if (engine == null) {
            handler.removeCallbacksAndMessages(null)
            val data = if (raw != null) CardioEngine.fresh(JSONObject(raw)) else read(this)?.apply {
                put("status", "paused"); put("autoPaused", false); put("recovered", true)
            }
            if (data == null) { stopSelf(); return START_NOT_STICKY }
            if (raw == null) data.put("sequence", CardioSampleJournal.reconcile(samplesFile(this), data.optLong("sequence", -1)))
            engine = CardioEngine(data, ::say); current = data
            prepareSpeech(data)
            persist()
            if (!data.optBoolean("indoor") && checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
                try { locations.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0f, this) }
                catch (_: Exception) { engine?.gpsUnavailable() }
            }
            handler.post(ticker)
        }
        return START_STICKY
    }
    private fun say(message: String) {
        if (message.isBlank()) return
        val event = engine?.state?.optJSONObject("audioEvent") ?: return
        if (speech?.ready == true) {
            deliver(event)
        } else if (pendingSpeech == null || event.optInt("priority") >= 80) {
            // At most one instruction survives initialization. A pause, resume,
            // goal or step change replaces everything that came before it.
            pendingSpeech = event
        }
    }

    private fun deliver(event: JSONObject) {
        val e = engine ?: return
        if (!e.canSpeak(event)) return
        val ok = speech?.speak(event.getString("text"), event.optInt("priority") >= 80)
        e.state.put("audioUnavailable", ok != true)
    }

    override fun onLocationChanged(location: Location) {
        if ((SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos) / 1e9 > 5) return
        val sample = engine?.location(location.latitude, location.longitude, location.accuracy.toDouble(),
            if (location.hasSpeed()) location.speed.toDouble() else null,
            location.elapsedRealtimeNanos / 1e9, location.time,
            if (Build.VERSION.SDK_INT >= 26 && location.hasSpeedAccuracy()) location.speedAccuracyMetersPerSecond.toDouble() else null,
            SystemClock.elapsedRealtimeNanos() / 1e9) ?: return
        try { samplesFile(this).appendText(sample.toString() + "\n") }
        catch (_: Exception) { engine?.pause(); engine?.state?.put("storageError", true) }
    }
    override fun onProviderDisabled(provider: String) { engine?.gpsUnavailable() }
    override fun onProviderEnabled(provider: String) {
        if (provider == LocationManager.GPS_PROVIDER) engine?.state?.put("gps", "gpsWaiting")
    }
    @Deprecated("Legacy callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    fun pause() { engine?.pause(); persist() }
    fun setAudioEnabled(enabled: Boolean) {
        val state = engine?.state ?: return
        state.put("audioEnabled", enabled)
        prepareSpeech(state)
        persist()
    }
    fun resume() { engine?.resume(); persist() }
    fun finish() { engine?.finish(); persist(); handler.postDelayed({ stopSelf() }, 10000) }
    fun releaseCompleted() {
        if (engine?.state?.optString("status") == "completed") {
            engine = null; handler.removeCallbacks(ticker); locations.removeUpdates(this)
            // Let the last spoken cue finish, but never re-persist an acknowledged journal.
            handler.postDelayed({ stopSelf() }, 10000)
        }
    }
    fun discard() {
        closeSpeech()
        engine = null; current = null; handler.removeCallbacksAndMessages(null)
        locations.removeUpdates(this); stopSelf()
    }
    private fun persist() {
        val value = engine?.state ?: return
        try {
            write(this, value)
            lastPersist = SystemClock.elapsedRealtime(); current = value
        } catch (_: Exception) { value.put("storageError", true); engine?.pause() }
    }
    override fun onDestroy() {
        handler.removeCallbacks(ticker); locations.removeUpdates(this)
        persist()
        closeSpeech()
        if (wakeLock?.isHeld == true) wakeLock?.release()
        instance = null
        super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null
    companion object {
        var instance: CardioService? = null
        var current: JSONObject? = null
        fun stateFile(context: Context) = File(context.filesDir, "cardio-session.json")
        fun samplesFile(context: Context) = File(context.filesDir, "cardio-samples.jsonl")
        fun write(context: Context, value: JSONObject) {
            val file = AtomicFile(stateFile(context)); val stream = file.startWrite()
            try { stream.write(value.toString().toByteArray()); file.finishWrite(stream) }
            catch (e: Exception) { file.failWrite(stream); throw e }
        }
        fun read(context: Context): JSONObject? = current ?: try {
            JSONObject(String(AtomicFile(stateFile(context)).readFully()))
        } catch (_: Exception) { null }
    }
}
