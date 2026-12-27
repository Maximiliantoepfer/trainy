package com.example.trainy

import org.junit.Assert.*
import org.junit.Test
import org.json.JSONArray
import org.json.JSONObject

class CardioEngineTest {
    @Test fun recoveredRecorderKeepsMeasuredWorkButDropsTheOldFixAndPendingAutoResume() {
        val e = engine(listOf(step("run", 2000.0, "distance")))
        e.tick(0.0)
        for (t in 1..12) {
            e.location(52.0 + .00004 * t, 13.0, 3.0, 4.4, t.toDouble(), t * 1000L, .1)
            e.tick(t.toDouble())
        }
        val data = JSONObject(e.state.toString())
        val meters = data.getDouble("distanceMeters")
        assertTrue(meters > 40.0)
        assertTrue(data.has("speed"))
        data.put("autoPaused", true)
        CardioEngine.markRecovered(data)
        assertEquals("paused", data.getString("status"))
        assertFalse(data.getBoolean("autoPaused"))
        assertTrue(data.getBoolean("hadPause"))
        assertEquals("gpsWaiting", data.getString("gps"))
        assertFalse(data.has("speed"))
        val restored = CardioEngine(data) {}
        restored.resume()
        restored.tick(200.0)
        restored.location(53.0, 13.0, 3.0, 4.4, 201.0, 201000L, .1)
        restored.tick(201.0)
        assertEquals(meters, data.getDouble("distanceMeters"), .001)
        assertEquals(13.0, data.getDouble("activeSeconds"), .001)
        restored.finish()
        val complete = data.toString()
        CardioEngine.markRecovered(data)
        assertEquals(complete, data.toString())
    }

    @Test fun queuedSpeechExpiresOnPauseMuteAndTimeout() {
        val e = engine(listOf(step("run", 120.0)), indoor = true)
        e.tick(0.0); e.tick(60.0)
        val half = e.state.getJSONObject("audioEvent")
        assertTrue(e.canSpeak(half))
        e.pause()
        assertFalse(e.canSpeak(half))
        val paused = e.state.getJSONObject("audioEvent")
        assertTrue(e.canSpeak(paused))
        e.resume()
        assertFalse(e.canSpeak(paused))
        val resume = e.state.getJSONObject("audioEvent")
        e.state.put("audioEnabled", false)
        assertFalse(e.canSpeak(resume))
        e.state.put("audioEnabled", true)
        e.tick(70.0); e.tick(80.0)
        assertFalse(e.canSpeak(resume))
    }
    @Test fun oneStationaryFixThenTunnelDoesNotPauseOrCoach() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("run", 120.0)), cues = cues)
        e.tick(0.0)
        assertEquals("gpsWaiting", e.state.getString("gps"))
        e.location(52.0, 13.0, 3.0, 0.0, 0.0, 0)
        for (t in 1..12) e.tick(t.toDouble())
        assertEquals("active", e.state.getString("status"))
        assertEquals("gpsLost", e.state.getString("gps"))
        assertFalse(e.state.has("speed"))
        assertEquals(listOf("gpsLost"), cues)
        e.location(52.0, 13.0, 3.0, 0.0, 13.0, 13000)
        e.tick(13.0)
        assertEquals("active", e.state.getString("status"))
    }

    private fun assertRouteBreak(sample: JSONObject) {
        assertFalse(sample.getBoolean("active"))
        assertEquals("phone_gps", sample.getString("source"))
        assertFalse(sample.has("latitude"))
        assertFalse(sample.has("longitude"))
        assertFalse(sample.has("speed"))
    }

    @Test fun waitForGpsIsOptInAndNeverConsumesTheCountdownWhileWaiting() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("run", 120.0)), cues = cues)
        e.state.put("waitForGps", true).put("countdown", 3.0)
        e.tick(0.0); e.tick(20.0)
        assertEquals(3.0, e.state.getDouble("countdown"), .001)
        assertEquals(0.0, e.state.getDouble("activeSeconds"), .001)
        val waiting = e.location(52.0, 13.0, 3.0, 0.0, 22.0, 22000)!!
        assertRouteBreak(waiting)
        e.tick(22.0); e.tick(25.0)
        assertEquals(listOf("start run"), cues)
        assertEquals(0.0, e.state.getDouble("activeSeconds"), .001)
        val running = e.location(52.0, 13.0, 3.0, 1.0, 26.0, 26000)!!
        assertEquals(waiting.getInt("sequence") + 1, running.getInt("sequence"))
        assertTrue(running.getBoolean("active"))
        assertEquals(52.0, running.getDouble("latitude"), .001)
        assertEquals(13.0, running.getDouble("longitude"), .001)
    }

    @Test fun routeSpokenRemainderMatchesDisplayAndSkipsZero() {
        for (distance in listOf(2600.0, 4000.0)) {
            val cues = mutableListOf<String>()
            val e = engine(listOf(step("warm", 100.0), step("Locker", 2000.0, "distance")
                .put("routeTotalMeters", 4000.0).put("startCue", "Estimated 2 km")), indoor = true, cues = cues)
            e.state.put("locale", "de-DE").put("stepMeters", distance).put("distanceMeters", distance)
            e.tick(0.0); e.tick(85.0)
            assertEquals(listOf("Danach Locker bis 4 km."), cues)
            cues.clear()
            e.tick(100.0)
            if (distance == 4000.0) {
                assertEquals(listOf("goalReached"), cues)
                assertTrue(e.state.getBoolean("goalReached"))
            } else {
                assertEquals(1400.0, e.state.getDouble("stepTargetAmount"), .001)
                assertEquals(listOf("Locker. Noch 1,4 km."), cues)
                e.state.put("stepMeters", 700.0).put("distanceMeters", 3300.0)
                e.tick(101.0)
                assertEquals("half. Locker. Noch 0,7 km.", cues.last())
            }
        }
    }

    @Test fun skippedStepsNeverQueueExpiredInstructions() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("a", 5.0), step("b", 5.0), step("c", 30.0)), indoor = true, cues = cues)
        e.state.put("countdown", 3.0)
        e.tick(0.0); e.tick(16.0)
        assertEquals(listOf("start c"), cues)
        assertEquals(2, e.state.getJSONArray("results").length())
    }

    @Test fun earlyFinishIsExplicitEvenAtZeroOrExactlyBetweenSteps() {
        for (t in listOf(0.0, 5.0, 9.9, 10.0, 11.0)) {
            val e = engine(listOf(step("a", 5.0), step("b", 5.0)), indoor = true)
            e.tick(0.0); e.tick(t); e.finish()
            assertEquals(t < 10, e.state.getBoolean("finishedEarly"))
            if (t == 5.0) {
                assertEquals(1, e.state.getJSONArray("results").length())
                assertFalse(e.state.getJSONArray("results").getJSONObject(0).getBoolean("partial"))
            }
        }
    }

    @Test fun extraRunningNeverImprovesPlannedCoverage() {
        val e = engine(listOf(step("run", 1200.0)))
        e.tick(0.0)
        for (t in 1..1800) {
            if (t >= 240) e.location(52.0, 13.0, 3.0, 2.0, t.toDouble(), t * 1000L)
            e.tick(t.toDouble())
        }
        e.finish()
        assertEquals(960.0, e.state.getDouble("plannedGpsCoveredSeconds"), .001)
        assertEquals(1560.0, e.state.getDouble("gpsCoveredSeconds"), .001)
    }
    @Test fun measurementContractReplayV2() {
        val cases = JSONObject(java.io.File("../../test/fixtures/gps_measurement_v2.json").readText()).getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val fixture = cases.getJSONObject(i)
            val e = engine(listOf(step("run", 1000.0, "distance")))
            e.state.put("autoPause", false)
            val samples = fixture.getJSONArray("samples")
            for (n in 0 until samples.length()) {
                val p = samples.getJSONObject(n)
                e.tick(p.getDouble("received"))
                e.location(p.getDouble("lat"), p.getDouble("lon"), p.getDouble("accuracy"),
                    if (p.isNull("speed")) null else p.getDouble("speed"), p.getDouble("time"),
                    (p.getDouble("time") * 1000).toLong(),
                    if (p.isNull("speedAccuracy")) null else p.getDouble("speedAccuracy"), p.getDouble("received"))
            }
            val meters = e.state.optDouble("distanceMeters")
            assertTrue("${fixture.getString("name")}: $meters", meters in fixture.getDouble("minMeters")..fixture.getDouble("maxMeters"))
            assertEquals(fixture.getString("name"), fixture.getString("paceQuality"), e.state.optString("paceQuality"))
        }
    }
    @Test fun goalRemainsCompletedThroughExtraPauseAndRecovery() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("run", 10.0)), indoor = true, cues = cues)
        e.tick(0.0); e.tick(15.0)
        assertEquals(5.0, e.state.getDouble("stepSeconds"), .001)
        e.pause()
        val recovered = CardioEngine(JSONObject(e.state.toString()), cues::add)
        recovered.resume(); recovered.tick(20.0); recovered.tick(25.0); recovered.finish()
        assertTrue(recovered.state.getBoolean("goalReached"))
        val results = recovered.state.getJSONArray("results")
        assertEquals(10.0, results.getJSONObject(0).getDouble("seconds"), .001)
        assertEquals(10.0, results.getJSONObject(1).getDouble("seconds"), .001)
        assertFalse(results.getJSONObject(1).getBoolean("partial"))
        assertTrue(results.getJSONObject(1).getBoolean("continuation"))
        assertEquals(1, cues.count { it == "goalReached" })
    }
    @Test fun staleDuplicateAndFutureSamplesNeverAddDistance() {
        val e = engine(listOf(step("run", 1000.0, "distance")))
        e.location(52.0, 13.0, 3.0, 2.0, 0.0, 0, .1)
        assertNull(e.location(52.0001, 13.0, 3.0, 2.0, 0.0, 0, .1))
        assertNull(e.location(52.0001, 13.0, 3.0, 2.0, 1.0, 1000, .1, 10.0))
        assertNull(e.location(52.0001, 13.0, 3.0, 2.0, 15.0, 15000, .1, 10.0))
        assertEquals(0.0, e.state.optDouble("distanceMeters"), .001)
    }
    @Test fun routeGoalIncludesPriorTimeStepsAndKeepsOvershoot() {
        val e = engine(listOf(step("warm", 5.0), step("easy", 10.0, "distance").put("routeTotalMeters", 20.0)))
        e.state.put("autoPause", false)
        for (t in 0..15) {
            e.tick(t.toDouble())
            e.location(52.0 + t * 2.0 / 111195, 13.0, 3.0, 2.0, t.toDouble(), t * 1000L, .1)
        }
        assertTrue(e.state.getBoolean("goalReached"))
        val results = e.state.getJSONArray("results")
        val planned = results.getJSONObject(0).getDouble("meters") + results.getJSONObject(1).getDouble("meters")
        assertEquals(20.0, planned, .2)
        assertTrue(e.state.getDouble("stepMeters") > 7)
        assertEquals("active", e.state.getString("status"))
    }
    @Test fun sustainedToleranceGraceAndCooldownShareDisplayedPace() {
        val cues = mutableListOf<String>()
        val s = step("easy", 400.0).put("primaryTarget", "pace").put("maxSpeed", 1000.0/570).put("intensity", "easy")
        val e = engine(listOf(s), cues = cues)
        val speed = 1000.0/480
        for (t in 0..150) {
            e.tick(t.toDouble())
            e.location(52.0 + t * speed / 111195, 13.0, 3.0, speed, t.toDouble(), t * 1000L, .1)
            if (t == 49) assertEquals(0, cues.count { it == "slower" })
            if (t == 60) assertEquals(1, cues.count { it == "slower" })
            if (t == 130) assertEquals(1, cues.count { it == "slower" })
        }
        assertEquals(2, cues.count { it == "slower" })
        assertEquals(speed, e.state.getDouble("speed"), .001)
    }
    @Test fun stationaryFixesWithoutSpeedStillAutoPause() {
        val e = engine(listOf(step("a", 300.0)))
        for (second in 0..35) {
            e.tick(second.toDouble())
            e.location(52.0 + minOf(second, 5) * .000009, 13.0, 3.0, null, second.toDouble(), second * 1000L)
        }
        assertEquals("paused", e.state.getString("status"))
        assertTrue(e.state.getBoolean("autoPaused"))
    }
    @Test fun delayedTickKeepsMonotonicTimeAndCountdownOvershoot() {
        val e = engine(listOf(step("a", 10.0), step("b", 20.0)), indoor = true)
        e.state.put("countdown", 3.0)
        e.tick(0.0); e.tick(18.0)
        assertEquals(15.0, e.state.getDouble("activeSeconds"), .001)
        assertEquals(1, e.state.getInt("index"))
        assertEquals(5.0, e.state.getDouble("stepSeconds"), .001)
    }
    @Test fun lateFixSplitsDistanceAcrossTimeBoundary() {
        val e = engine(listOf(step("a", 5.0), step("b", 50.0, "distance")))
        e.tick(0.0); e.location(52.0, 13.0, 3.0, 2.0, 0.0, 0)
        e.tick(10.0)
        e.location(52.000179864, 13.0, 3.0, 2.0, 10.0, 10000)
        assertEquals(10.0, e.state.getJSONArray("results").getJSONObject(0).getDouble("meters"), .1)
        assertEquals(10.0, e.state.getDouble("stepMeters"), .1)
        assertEquals(20.0, e.state.getDouble("distanceMeters"), .1)
    }
    @Test fun optingOutOfSpeechDoesNotDisableRecording() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("a", 60.0)), indoor = true, cues = cues)
        e.state.put("audioEnabled", false)
        e.tick(0.0); e.tick(60.0)
        assertEquals("active", e.state.getString("status"))
        assertTrue(e.state.getBoolean("goalReached"))
        assertTrue(cues.isEmpty())
    }
    @Test fun sharedPlatformReplay() {
        val file = java.io.File("../../test/fixtures/cardio_replay.json")
        val cases = JSONObject(file.readText()).getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val fixture = cases.getJSONObject(i)
            val state = CardioEngine.fresh(JSONObject().put("version", 1).put("sessionId", fixture.getString("name"))
                .put("indoor", fixture.getBoolean("indoor")).put("steps", fixture.getJSONArray("steps")))
            state.put("countdown", 0)
            val engine = CardioEngine(state) {}
            val ticks = fixture.getJSONArray("ticks")
            for (n in 0 until ticks.length()) engine.tick(ticks.getDouble(n))
            assertEquals(fixture.getString("expectedStatus"), state.getString("status"))
            assertEquals(fixture.getDouble("expectedSeconds"), state.getDouble("activeSeconds"), .001)
            assertEquals(fixture.getInt("expectedIndex"), state.getInt("index"))
        }
    }
    @Test fun slowRunningWithoutSpeedAccumulatesAgainstAnchor() {
        val e = engine(listOf(step("a", 1000.0, "distance")))
        for (second in 0..60) {
            e.tick(second.toDouble())
            e.location(52.0 + second * .000009, 13.0, 5.0, null, second.toDouble(), second * 1000L)
        }
        assertTrue(e.state.getDouble("distanceMeters") > 55)
        assertTrue(e.state.getDouble("distanceMeters") < 65)
    }
    @Test fun distanceOvershootUsesLatestFixIntervalNotWholeRun() {
        val e = engine(listOf(step("a", 1000.0, "distance"), step("b", 60.0)))
        e.location(52.0, 13.0, 5.0, 10.0, 100.0, 100000)
        e.state.put("stepMeters", 950.0).put("stepSeconds", 910.0)
            .put("distanceMeters", 950.0).put("activeSeconds", 910.0)
        e.location(52.00089932, 13.0, 5.0, 10.0, 110.0, 110000)
        assertEquals(1, e.state.getInt("index"))
        assertEquals(5.0, e.state.getDouble("stepSeconds"), .01)
        assertEquals(50.0, e.state.getDouble("stepMeters"), .1)
    }
    @Test fun routeMarksPauseAndCueIdentitySurvivesRecovery() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("a", 60.0)), indoor = false, cues = cues)
        for (second in 0..35) e.tick(second.toDouble())
        e.pause()
        assertRouteBreak(e.location(52.0, 13.0, 5.0, 1.0, 36.0, 36000)!!)
        val resumed = CardioEngine(JSONObject(e.state.toString()), cues::add)
        resumed.resume()
        for (second in 36..80) resumed.tick(second.toDouble())
        resumed.finish()
        assertEquals(1, cues.count { it == "half a" })
        assertEquals(1, cues.count { it == "completed" })
    }
    private fun step(id: String, amount: Double, goal: String = "time", movement: String = "run") = JSONObject()
        .put("id", id).put("amount", amount).put("goal", goal).put("movement", movement).put("primaryTarget", "effort")
        .put("displayName", id).put("startCue", "start $id").put("halfCue", "half $id").put("nearCue", "near $id")
    private fun engine(steps: List<JSONObject>, indoor: Boolean = false, cues: MutableList<String> = mutableListOf()): CardioEngine {
        val state = CardioEngine.fresh(JSONObject().put("version", 1).put("sessionId", "test")
            .put("sport", "running").put("indoor", indoor).put("autoPause", true)
            .put("steps", JSONArray(steps)).put("messages", JSONObject().put("paused", "paused").put("resume", "resume").put("completed", "completed").put("faster", "faster").put("slower", "slower")))
        state.put("countdown", 0.0)
        return CardioEngine(state, cues::add)
    }
    @Test fun timedRepeatsFinishWithoutUiAndPreserveOvershoot() {
        val e = engine(listOf(step("a", 2.5), step("b", 2.5)), indoor = true)
        for (second in 0..6) e.tick(second.toDouble())
        assertEquals("active", e.state.getString("status"))
        assertTrue(e.state.getBoolean("goalReached"))
        assertEquals(6.0, e.state.getDouble("activeSeconds"), .001)
        assertEquals(2, e.state.getJSONArray("results").length())
        assertEquals(2.5, e.state.getJSONArray("results").getJSONObject(0).getDouble("seconds"), .001)
    }
    @Test fun missingGpsDoesNotMeanStoppedAndCannotCompleteDistance() {
        val e = engine(listOf(step("a", 100.0, "distance")))
        for (second in 0..30) e.tick(second.toDouble())
        assertEquals("active", e.state.getString("status"))
        assertEquals("gpsLost", e.state.getString("gps"))
        assertEquals(0.0, e.state.getDouble("distanceMeters"), .001)
    }
    @Test fun stationaryFixesPauseAfterTenSecondsAndMovementResumes() {
        val e = engine(listOf(step("a", 300.0)))
        for (second in 0..10) {
            e.location(52.0, 13.0, 5.0, 0.0, second.toDouble(), second * 1000L)
            e.tick(second.toDouble())
        }
        assertEquals("paused", e.state.getString("status"))
        assertTrue(e.state.getBoolean("autoPaused"))
        assertRouteBreak(e.location(52.00001, 13.0, 5.0, 1.0, 11.0, 11000)!!)
        assertEquals("active", e.state.getString("status"))
        assertEquals(0.0, e.state.getDouble("distanceMeters"), .001)
    }
    @Test fun walkingRecoveryKeepsItsClockWhenStationary() {
        val e = engine(listOf(step("rest", 30.0, movement = "walk")))
        for (second in 0..20) { e.location(52.0, 13.0, 5.0, 0.0, second.toDouble(), second * 1000L); e.tick(second.toDouble()) }
        assertEquals("active", e.state.getString("status"))
        assertEquals(20.0, e.state.getDouble("activeSeconds"), .001)
    }
    @Test fun inaccurateFixesAndTeleportsAreRejected() {
        val e = engine(listOf(step("a", 1000.0, "distance")))
        assertNull(e.location(52.0, 13.0, 80.0, 2.0, 0.0, 0))
        assertNull(e.location(52.0, 13.0, Double.NaN, 2.0, 0.0, 0))
        assertNull(e.location(91.0, 13.0, 5.0, 2.0, 0.0, 0))
        assertNotNull(e.location(52.0, 13.0, 5.0, 2.0, 1.0, 1000))
        assertNull(e.location(53.0, 14.0, 5.0, 2.0, 2.0, 2000))
        assertEquals(0.0, e.state.getDouble("distanceMeters"), .001)
    }
    @Test fun manualPauseNeverAutoResumes() {
        val e = engine(listOf(step("a", 100.0)))
        e.pause()
        e.location(52.0, 13.0, 5.0, 3.0, 1.0, 1000); e.tick(1.0)
        assertEquals("paused", e.state.getString("status"))
        e.resume(); e.tick(3.0); e.tick(4.0)
        assertEquals(1.0, e.state.getDouble("activeSeconds"), .001)
    }
    @Test fun paceCuesHaveGraceSustainedDeviationAndCooldown() {
        val cues = mutableListOf<String>()
        val s = step("a", 300.0).put("primaryTarget", "pace").put("minSpeed", 2.5).put("maxSpeed", 3.0)
        val e = engine(listOf(s), cues = cues)
        for (second in 0..90) {
            e.location(52.0 + second * .000009, 13.0, 5.0, 1.0, second.toDouble(), second * 1000L)
            e.tick(second.toDouble())
        }
        assertEquals(1, cues.count { it == "faster" })
        assertEquals(0, cues.count { it == "slower" })
    }
    @Test fun halfwayAndNearEndAreEmittedOnce() {
        val cues = mutableListOf<String>()
        val e = engine(listOf(step("a", 60.0)), indoor = true, cues = cues)
        for (second in 0..65) e.tick(second.toDouble())
        assertEquals(1, cues.count { it == "half a" }); assertEquals(1, cues.count { it == "near a" })
        val count = e.state.getJSONArray("results").length(); e.finish()
        assertEquals(count + 1, e.state.getJSONArray("results").length())
        assertTrue(e.state.getJSONArray("results").getJSONObject(count).getBoolean("continuation"))
        assertFalse(e.state.getJSONArray("results").getJSONObject(count).getBoolean("partial"))
    }
    @Test fun easyAndRecoveryRespectOnlyExplicitMinimumsAndKeepGpsTolerance() {
        for (intensity in listOf("easy", "recovery")) {
            fun corrections(pace: Double, source: String, minimum: Boolean, maximum: Boolean): List<String> {
                val cues = mutableListOf<String>()
                val s = step(intensity, 300.0).put("intensity", intensity)
                    .put("primaryTarget", "pace").put("targetSource", source)
                if (minimum) s.put("minSpeed", 1000.0 / 330)
                if (maximum) s.put("maxSpeed", 1000.0 / 330)
                val e = engine(listOf(s), cues = cues)
                val speed = 1000.0 / pace
                for (second in 0..70) {
                    e.location(52.0 + second * speed / 111195, 13.0, 3.0, speed, second.toDouble(), second * 1000L, .1)
                    e.tick(second.toDouble())
                    if (second < 50) assertTrue(cues.isEmpty())
                }
                return cues
            }
            assertEquals(listOf("faster"), corrections(410.0, "manual", minimum = true, maximum = true))
            assertEquals(listOf("faster"), corrections(410.0, "manual", minimum = true, maximum = false))
            assertTrue(corrections(370.0, "manual", minimum = true, maximum = true).isEmpty())
            assertTrue(corrections(410.0, "manual", minimum = false, maximum = true).isEmpty())
            assertTrue(corrections(410.0, "easyReported", minimum = true, maximum = true).isEmpty())
            assertEquals(listOf("slower"), corrections(250.0, "easyReported", minimum = false, maximum = true))
        }
    }
    @Test fun easyPaceCapNeverAsksForAccelerationButWarnsWhenTooFast() {
        for (speed in listOf(1.0, 4.0)) {
            val cues = mutableListOf<String>()
            val s = step("easy", 300.0).put("primaryTarget", "pace").put("maxSpeed", 2.5)
                .put("intensity", "easy").put("minSpeed", 2.0)
            val e = engine(listOf(s), cues = cues)
            for (second in 0..90) {
                e.location(52.0 + second * speed / 111195, 13.0, 5.0, speed, second.toDouble(), second * 1000L, .1)
                e.tick(second.toDouble())
            }
            assertEquals(0, cues.count { it == "faster" })
            assertEquals(if (speed > 2.5) 1 else 0, cues.count { it == "slower" })
        }
    }
    @Test fun standingRecoveryRunsItsTimerAndNextRunStillAutoPauses() {
        val rest = step("rest", 15.0, movement = "rest").put("standingRecovery", true)
        val e = engine(listOf(rest, step("run", 300.0)))
        for (second in 0..30) {
            e.location(52.0, 13.0, 5.0, 0.0, second.toDouble(), second * 1000L)
            e.tick(second.toDouble())
        }
        assertEquals(1, e.state.getJSONArray("results").length())
        assertEquals("paused", e.state.getString("status"))
    }
}
