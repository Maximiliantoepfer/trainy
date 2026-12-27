package com.example.trainy

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.ConnectivityManager
import android.location.LocationManager
import android.os.Build
import android.provider.Settings
import android.speech.tts.TextToSpeech
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

class MainActivity : FlutterFragmentActivity(), CardioHostApi {
    private val healthAdapter by lazy { HealthAdapter(this) }
    private var permissionReply: ((Result<String>) -> Unit)? = null
    private var permissionOutdoor = true
    private var requestedLocale = "en"
    private var preparing = false
    private var preview: CardioSpeech? = null
    private val sampleCursor = CardioSampleJournal()
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CardioHostApi.setUp(flutterEngine.dartExecutor.binaryMessenger, this)
        HealthHostApi.setUp(flutterEngine.dartExecutor.binaryMessenger, healthAdapter)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trainy/network")
            .setMethodCallHandler { call, result ->
                if (call.method != "hasDefaultNetwork") {
                    result.notImplemented()
                } else {
                    val manager = getSystemService(ConnectivityManager::class.java)
                    result.success(manager?.let { it.activeNetwork != null })
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "trainy/cardio_preview")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "voiceReady" -> checkVoice(call.argument<String>("locale").orEmpty()) {
                        result.success(it)
                    }
                    "installVoice" -> result.success(openVoiceInstaller())
                    "speak" -> {
                        stopPreview()
                        val text = call.argument<String>("text").orEmpty()
                        val locale = call.argument<String>("locale") ?: "en"
                        if (text.isBlank() || CardioService.current != null) {
                            result.success(false)
                        } else {
                            val player = CardioSpeech(this)
                            preview = player
                            player.prepare(locale) { ready ->
                                result.success(ready && player.speak(text, interrupt = true))
                            }
                        }
                    }
                    "stop" -> { stopPreview(); result.success(true) }
                    else -> result.notImplemented()
                }
            }
    }
    private fun openVoiceInstaller(): Boolean {
        return try {
            val engine = Settings.Secure.getString(contentResolver, Settings.Secure.TTS_DEFAULT_SYNTH)
            startActivity(Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA).setPackage(engine))
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun stopPreview() {
        preview?.close()
        preview = null
    }
    override fun onStop() {
        stopPreview()
        super.onStop()
    }
    override fun capabilities() = JSONObject().put("available", true).put("indoorBackground", true).toString()
    override fun prepare(outdoor: Boolean, locale: String, callback: (Result<String>) -> Unit) {
        if (preparing) { callback(Result.failure(IllegalStateException("permission_pending"))); return }
        preparing = true; requestedLocale = locale; permissionOutdoor = outdoor
        if (outdoor && !gpsEnabled()) {
            preparing = false; callback(Result.success("location_disabled")); return
        }
        val needed = if (outdoor) Manifest.permission.ACCESS_FINE_LOCATION else if (Build.VERSION.SDK_INT >= 29) Manifest.permission.ACTIVITY_RECOGNITION else null
        if (needed == null || checkSelfPermission(needed) == PackageManager.PERMISSION_GRANTED) {
            probeSpeech(callback); return
        }
        if (permissionReply != null) { callback(Result.failure(IllegalStateException("permission_pending"))); return }
        permissionReply = callback
        requestPermissions(if (outdoor) arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION) else arrayOf(needed), 4701)
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 4701) {
            val needed = if (permissionOutdoor) Manifest.permission.ACCESS_FINE_LOCATION else Manifest.permission.ACTIVITY_RECOGNITION
            val reply = permissionReply
            if (reply != null) {
                if (checkSelfPermission(needed) == PackageManager.PERMISSION_GRANTED) probeSpeech(reply)
                else { preparing = false; reply(Result.success(if (permissionOutdoor && checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED) "approximate" else "denied")) }
            }
            permissionReply = null
        }
    }
    private fun probeSpeech(callback: (Result<String>) -> Unit) {
        if (requestedLocale.isBlank()) {
            preparing = false
            callback(Result.success("ready"))
            return
        }
        checkVoice(requestedLocale) { ready ->
            preparing = false
            callback(Result.success(if (ready) "ready" else "ready_silent"))
        }
    }
    // Voice setup must never prompt for location or physical activity permissions.
    private fun checkVoice(locale: String, callback: (Boolean) -> Unit) {
        val probe = CardioSpeech(this)
        probe.prepare(locale) { ready ->
            probe.close()
            callback(ready)
        }
    }
    private fun requireAccess(data: JSONObject) {
        permissionOutdoor = !data.optBoolean("indoor")
        val reason = CardioService.permissionFailure(this, permissionOutdoor)
        if (reason != null) throw FlutterError(reason)
    }

    private fun launchRecorder(data: JSONObject, resume: Boolean) {
        // The journal is authoritative. Never replay a stale snapshot after a cancel.
        val intent = Intent(this, CardioService::class.java)
            .putExtra("sessionId", data.getString("sessionId"))
            .putExtra("resume", resume)
        startForegroundService(intent)
    }

    override fun start(snapshotJson: String) {
        stopPreview()
        val existing = CardioService.read(this)
        check(existing == null) { "unacknowledged_session" }
        val data = JSONObject(snapshotJson)
        requireAccess(data)
        check(data.optInt("version") == 1 && data.getJSONArray("steps").length() > 0)
        // Commit before returning to Dart. A killed launch remains recoverable.
        val fresh = CardioEngine.fresh(data)
        CardioService.write(this, fresh)
        CardioService.current = fresh
        try {
            launchRecorder(fresh, resume = false)
        } catch (e: RuntimeException) {
            // A rejected launch never recorded a sample. Let Dart undo the pending start.
            android.util.AtomicFile(CardioService.stateFile(this)).delete()
            CardioService.current = null
            throw e
        }
    }
    override fun state(): String? {
        val value = CardioService.read(this) ?: return null
        if (CardioService.current == null) CardioEngine.markRecovered(value)
        return value.toString()
    }
    override fun recover(runtimeJson: String) {
        check(CardioService.read(this) == null)
        val data = JSONObject(runtimeJson)
        check(data.optInt("version") == 1 && data.getJSONArray("steps").length() > 0)
        CardioEngine.markRecovered(data)
        data.put("sequence", CardioSampleJournal.reconcile(CardioService.samplesFile(this), data.optLong("sequence", -1)))
        CardioService.write(this, data); CardioService.current = data
    }
    override fun discard() {
        CardioService.instance?.discard()
        android.util.AtomicFile(CardioService.stateFile(this)).delete()
        CardioService.samplesFile(this).delete(); CardioService.current = null
    }
    override fun samples(afterSequence: Long) = sampleCursor.read(CardioService.samplesFile(this), afterSequence, CardioService.read(this)?.optString("sessionId"))
    override fun pause() { CardioService.instance?.pause() }
    override fun setAudioEnabled(enabled: Boolean) {
        val service = CardioService.instance
        if (service != null && service.hasRecorder) {
            service.setAudioEnabled(enabled)
            return
        }
        val data = CardioService.read(this) ?: return
        if (data.optString("status") == "completed") return
        if (CardioService.current == null) CardioEngine.markRecovered(data)
        data.put("audioEnabled", enabled)
        CardioService.write(this, data)
        CardioService.current = data
    }
    override fun resume() {
        val data = CardioService.read(this) ?: return
        if (data.optString("status") == "completed") return
        val service = CardioService.instance
        if (service != null && service.hasRecorder) {
            service.resume()
            return
        }
        requireAccess(data)
        launchRecorder(data, resume = true)
    }
    override fun finish() {
        val service = CardioService.instance
        if (service != null && service.hasRecorder) service.finish() else {
            val value = CardioService.read(this) ?: return
            if (CardioService.current == null) CardioEngine.markRecovered(value)
            CardioEngine(value) {}.finish()
            CardioService.write(this, value); CardioService.current = value
        }
    }
    override fun acknowledge(sessionId: String) {
        val data = CardioService.read(this) ?: return
        check(data.optString("sessionId") == sessionId && data.optString("status") == "completed")
        CardioService.instance?.releaseCompleted()
        android.util.AtomicFile(CardioService.stateFile(this)).delete()
        CardioService.samplesFile(this).delete(); CardioService.current = null
    }
    private fun gpsEnabled() = (getSystemService(LOCATION_SERVICE) as LocationManager).isProviderEnabled(LocationManager.GPS_PROVIDER)
    override fun openSettings() {
        startActivity(if (permissionOutdoor && !gpsEnabled()) Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
    }
}
