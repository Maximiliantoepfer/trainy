package com.example.trainy

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CardioLiveCueTest {
    private val cues = mutableListOf<String>()
    private val step = JSONObject().put("id", "run").put("goal", "time").put("amount", 300.0)
        .put("primaryTarget", "pace").put("minSpeed", 2.5).put("maxSpeed", 3.0)
    private val engine = CardioEngine(CardioEngine.fresh(JSONObject().put("version", 1)
        .put("steps", JSONArray().put(step))).put("countdown", 0.0)) { cues.add(it) }

    @Test fun kilometreOrMileSplitReportsActiveTimeOnceWithoutReplay() {
        for ((language, unit, expected) in listOf(
            Triple("de-DE", 1000.0, "1 Kilometer. Aktive Zeit 6 Minuten 1 Sekunde."),
            Triple("en-GB", 1609.344, "1 mile. Active time 6 minutes 1 second."))) {
            cues.clear()
            val data = CardioEngine.fresh(JSONObject().put("version", 1).put("locale", language)
                .put("sport", "running").put("unitMeters", unit).put("steps", JSONArray().put(step)))
                .put("countdown", 0).put("distanceMeters", unit - 2)
                .put("stepSeconds", 60).put("activeSeconds", 361).put("elapsedSeconds", 623)
            val e = CardioEngine(data, cues::add)
            e.location(52.0, 13.0, 3.0, 4.0, 10.0, 10000)
            e.location(52.00004, 13.0, 3.0, 4.0, 11.0, 11000)
            e.location(52.00008, 13.0, 3.0, 4.0, 12.0, 12000)
            assertEquals(listOf(expected), cues)
            val recovered = CardioEngine(JSONObject(data.toString()), cues::add)
            recovered.location(52.00012, 13.0, 3.0, 4.0, 13.0, 13000)
            recovered.location(52.00016, 13.0, 3.0, 4.0, 14.0, 14000)
            assertEquals(listOf(expected), cues)
        }
    }

    @Test fun distanceToTimedRecoveryWinsOverKilometreWithNoDoublePrompt() {
        engine.state.put("sport", "running").put("distanceMeters", 998).put("stepSeconds", 100)
            .put("stepMeters", 398).put("steps", JSONArray()
                .put(JSONObject().put("id", "work").put("goal", "distance").put("amount", 400))
                .put(JSONObject().put("id", "pause").put("goal", "time").put("amount", 60)
                    .put("startCue", "Pause 1. Gehen. 1 Minute.")))
        engine.location(52.0, 13.0, 3.0, 4.0, 10.0, 10000)
        engine.location(52.00004, 13.0, 3.0, 4.0, 11.0, 11000)
        assertEquals(1, engine.state.getInt("index"))
        assertEquals(400.0, engine.state.getJSONArray("results").getJSONObject(0).getDouble("meters"), .001)
        assertEquals(listOf("Pause 1. Gehen. 1 Minute."), cues)
    }

    @Test fun missingGpsDuringTransitionIsPartOfTheSameInstruction() {
        engine.state.put("steps", JSONArray()
            .put(JSONObject().put("id", "start").put("goal", "time").put("amount", 6))
            .put(JSONObject().put("id", "interval").put("goal", "distance").put("amount", 400)
                .put("startCue", "Interval 1.")))
        engine.location(52.0, 13.0, 3.0, 1.0, 0.0, 0)
        engine.tick(0.0)
        engine.tick(6.0)
        assertEquals(listOf("Interval 1. gpsLost"), cues)
    }

    @Test fun explicitLossNotifiesOnceButNeverWhilePausedOrWaiting() {
        engine.location(52.0, 13.0, 3.0, 1.0, 0.0, 0)
        engine.gpsUnavailable()
        engine.gpsUnavailable()
        engine.tick(1.0)
        assertEquals(listOf("gpsLost"), cues)
        engine.location(52.0, 13.0, 3.0, 1.0, 2.0, 2000)
        engine.pause()
        engine.gpsUnavailable()
        assertEquals(listOf("gpsLost", "paused"), cues)
        engine.resume()
        engine.state.put("countdown", 3.0)
        engine.location(52.0, 13.0, 3.0, 1.0, 4.0, 4000)
        engine.gpsUnavailable()
        assertEquals(1, cues.count { it == "gpsLost" })
    }

    @Test fun paceCorrectionRequiresSustainedDeviationInTheSameDirection() {
        engine.tick(0.0)
        for (second in 30..70) {
            engine.location(52.0, 13.0, 3.0, 1.0, second.toDouble(), second * 1000L)
            // Inject the smoothed speed to isolate cue timing from GPS filtering.
            engine.state.put("speed", if (second < 50) 1.0 else 4.0).put("paceQuality", "reliable")
            engine.tick(second.toDouble())
            if (second < 70) assertTrue(cues.isEmpty())
        }
        assertEquals(listOf("slower"), cues)
    }
}
