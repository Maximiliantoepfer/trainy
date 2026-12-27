package com.example.trainy

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/** One local voice and one active prompt. All state changes run on the main thread. */
internal class CardioSpeech(context: Context, private val onError: () -> Unit = {}) {
    private val app = context.applicationContext
    private val handler = Handler(Looper.getMainLooper())
    private val audio = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val attributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        .setAudioAttributes(attributes)
        .setOnAudioFocusChangeListener({ change -> if (change < 0) stop() }, handler)
        .build()
    private var tts: TextToSpeech? = null
    private var callback: ((Boolean) -> Unit)? = null
    private var nextId = 0L
    private var activeId: String? = null
    private val initTimeout = Runnable { initialized(false) }
    private val speechTimeout = Runnable { stop() }
    var ready = false
        private set

    fun prepare(language: String, result: (Boolean) -> Unit) {
        callback = result
        val locale = Locale.forLanguageTag(language.replace('_', '-'))
        handler.postDelayed(initTimeout, 5000)
        tts = TextToSpeech(app) { status ->
            handler.post {
                if (callback == null) return@post
                val speaker = tts
                val ok = status == TextToSpeech.SUCCESS && speaker != null && configure(speaker, locale)
                initialized(ok)
            }
        }
    }

    private fun configure(speaker: TextToSpeech, locale: Locale): Boolean {
        val voice = speaker.voices?.filter {
            !it.isNetworkConnectionRequired && it.locale.language == locale.language &&
                !it.features.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)
        }?.maxByOrNull { it.locale == locale } ?: return false
        if (speaker.setVoice(voice) != TextToSpeech.SUCCESS) return false
        speaker.setAudioAttributes(attributes)
        speaker.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) = ended(id)
            override fun onStop(id: String?, interrupted: Boolean) = ended(id)
            @Deprecated("Legacy callback")
            override fun onError(id: String?) = ended(id, true)
        })
        return true
    }

    private fun initialized(ok: Boolean) {
        handler.removeCallbacks(initTimeout)
        val reply = callback ?: return
        callback = null
        ready = ok
        reply(ok)
    }

    fun speak(text: String, interrupt: Boolean): Boolean {
        if (!ready || text.isBlank()) return false
        if (activeId != null && !interrupt) return true // Drop secondary hints instead of queuing them.
        if (activeId == null && audio.requestAudioFocus(focus) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        val id = (++nextId).toString()
        activeId = id
        if (tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS) {
            stop()
            return false
        }
        handler.removeCallbacks(speechTimeout)
        handler.postDelayed(speechTimeout, 30000)
        return true
    }

    private fun ended(id: String?, error: Boolean = false) {
        handler.post {
            // A flushed utterance may finish after the next one has started.
            if (id != null && id == activeId) {
                releaseFocus()
                if (error) onError()
            }
        }
    }

    private fun releaseFocus() {
        if (activeId == null) return
        activeId = null
        handler.removeCallbacks(speechTimeout)
        audio.abandonAudioFocusRequest(focus)
    }

    private fun stop() {
        tts?.stop()
        releaseFocus()
    }

    fun close() {
        initialized(false)
        ready = false
        stop()
        tts?.shutdown()
        tts = null
    }
}
