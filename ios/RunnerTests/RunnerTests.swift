import Flutter
import UIKit
import XCTest
import CoreLocation
@testable import Runner

class RunnerTests: XCTestCase {
  private func gpsEngine(speak: @escaping (String) -> Void) -> CardioEngine {
    let engine = CardioEngine(CardioEngine.fresh([
      "sessionId": "gps", "indoor": false, "autoPause": true,
      "steps": [["id": "run", "goal": "time", "amount": 1200.0, "movement": "run", "startCue": "start run"]]
    ]), speak: speak)
    engine.state["countdown"] = 0.0
    return engine
  }

  private func fix(speed: Double) -> CLLocation {
    CLLocation(coordinate: CLLocationCoordinate2D(latitude: 52, longitude: 13), altitude: 0,
               horizontalAccuracy: 3, verticalAccuracy: 3, course: 0, speed: speed, timestamp: Date())
  }

  func testSpokenSplitUsesActiveTimeAndNeverCompetesWithTheNextPhase() {
    let first = fix(speed: 4)
    let next = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 52.00004, longitude: 13), altitude: 0,
                          horizontalAccuracy: 3, verticalAccuracy: 3, course: 0, speed: 4, timestamp: Date())
    for (locale, unit, expected) in [
      ("de-DE", 1000.0, "1 Kilometer. Aktive Zeit 6 Minuten 1 Sekunde."),
      ("en-GB", 1609.344, "1 mile. Active time 6 minutes 1 second.")
    ] {
      var cues: [String] = []
      let engine = gpsEngine { cues.append($0) }
      engine.state["locale"] = locale
      engine.state["sport"] = "running"
      engine.state["unitMeters"] = unit
      engine.state["stepSeconds"] = 60.0
      engine.state["activeSeconds"] = 361.0
      engine.state["elapsedSeconds"] = 623.0
      engine.state["distanceMeters"] = unit - 2
      _ = engine.location(first, now: 10)
      _ = engine.location(next, now: 11)
      XCTAssertEqual(cues, [expected])
    }
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    engine.state["sport"] = "running"
    engine.state["distanceMeters"] = 998.0
    engine.state["stepMeters"] = 398.0
    engine.state["stepSeconds"] = 100.0
    engine.state["steps"] = [
      ["id": "work", "goal": "distance", "amount": 400.0],
      ["id": "pause", "goal": "time", "amount": 60.0, "startCue": "Pause 1. Gehen. 1 Minute."]
    ]
    _ = engine.location(first, now: 10)
    _ = engine.location(next, now: 11)
    XCTAssertEqual(cues, ["Pause 1. Gehen. 1 Minute."])
    XCTAssertEqual(engine.index, 1)
  }

  func testGPSLossAndPhaseChangeUseOneInstruction() {
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    engine.state["steps"] = [
      ["id": "start", "goal": "time", "amount": 6.0],
      ["id": "work", "goal": "distance", "amount": 400.0, "startCue": "Interval 1."]
    ]
    _ = engine.location(fix(speed: 1), now: 0)
    engine.tick(0)
    engine.tick(6)
    XCTAssertEqual(cues, ["Interval 1. gpsLost"])
  }

  func testExplicitLossNotifiesOnceButNeverWhilePausedOrWaiting() {
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    _ = engine.location(fix(speed: 1), now: 0)
    engine.gpsUnavailable()
    engine.gpsUnavailable()
    engine.tick(1)
    XCTAssertEqual(cues, ["gpsLost"])
    _ = engine.location(fix(speed: 1), now: 2)
    engine.pause()
    engine.gpsUnavailable()
    XCTAssertEqual(cues, ["gpsLost", "paused"])
    engine.resume()
    engine.state["countdown"] = 3.0
    _ = engine.location(fix(speed: 1), now: 4)
    engine.gpsUnavailable()
    XCTAssertEqual(cues.filter { $0 == "gpsLost" }.count, 1)
  }

  func testPaceCorrectionRequiresSustainedDeviationInTheSameDirection() {
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    engine.state["steps"] = [["id": "run", "goal": "time", "amount": 300.0,
                              "primaryTarget": "pace", "minSpeed": 2.5, "maxSpeed": 3.0]]
    engine.tick(0)
    for t in 30...70 {
      _ = engine.location(fix(speed: 1), now: Double(t))
      engine.state["speed"] = t < 50 ? 1.0 : 4.0
      engine.state["paceQuality"] = "reliable"
      engine.tick(Double(t))
      if t < 70 { XCTAssertTrue(cues.isEmpty) }
    }
    XCTAssertEqual(cues, ["slower"])
  }

  func testEasyAndRecoveryRespectOnlyExplicitMinimumsAndKeepGpsTolerance() {
    for intensity in ["easy", "recovery"] {
      func corrections(_ pace: Double, _ source: String, minimum: Bool, maximum: Bool) -> [String] {
        var cues: [String] = []
        let engine = gpsEngine { cues.append($0) }
        var step: [String: Any] = ["id": "run", "goal": "time", "amount": 300.0, "intensity": intensity,
                                   "primaryTarget": "pace", "targetSource": source]
        if minimum { step["minSpeed"] = 1000.0 / 330 }
        if maximum { step["maxSpeed"] = 1000.0 / 330 }
        engine.state["steps"] = [step]
        engine.tick(0)
        for t in 30...70 {
          _ = engine.location(fix(speed: 1000 / pace), now: Double(t))
          engine.state["speed"] = 1000 / pace
          engine.state["paceQuality"] = "reliable"
          engine.tick(Double(t))
          if t < 50 { XCTAssertTrue(cues.isEmpty) }
        }
        return cues
      }
      XCTAssertEqual(corrections(410, "manual", minimum: true, maximum: true), ["faster"])
      XCTAssertEqual(corrections(410, "manual", minimum: true, maximum: false), ["faster"])
      XCTAssertTrue(corrections(370, "manual", minimum: true, maximum: true).isEmpty)
      XCTAssertTrue(corrections(410, "manual", minimum: false, maximum: true).isEmpty)
      XCTAssertTrue(corrections(410, "easyReported", minimum: true, maximum: true).isEmpty)
      XCTAssertEqual(corrections(250, "easyReported", minimum: false, maximum: true), ["slower"])
    }
  }

  func testTunnelAndFreshStationaryFixes() {
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    engine.tick(0)
    XCTAssertEqual(engine.state["gps"] as? String, "gpsWaiting")
    _ = engine.location(fix(speed: 0), now: 0)
    for t in 1...12 { engine.tick(Double(t)) }
    XCTAssertEqual(engine.state["status"] as? String, "active")
    XCTAssertEqual(engine.state["gps"] as? String, "gpsLost")
    XCTAssertNil(engine.state["speed"])
    XCTAssertEqual(cues, ["gpsLost"])
    for t in 13...23 {
      _ = engine.location(fix(speed: 0), now: Double(t))
      engine.tick(Double(t))
      XCTAssertEqual(engine.state["status"] as? String, t < 23 ? "active" : "paused")
    }
    XCTAssertEqual(engine.state["autoPaused"] as? Bool, true)
    _ = engine.location(fix(speed: 2), now: 24)
    XCTAssertEqual(engine.state["status"] as? String, "active")
  }

  func testGpsWaitKeepsCountdownUntilFirstFix() {
    var cues: [String] = []
    let engine = gpsEngine { cues.append($0) }
    engine.state["waitForGps"] = true
    engine.state["countdown"] = 3.0
    engine.tick(0); engine.tick(20)
    XCTAssertEqual(engine.number("countdown"), 3)
    _ = engine.location(fix(speed: 0), now: 22)
    engine.tick(22); engine.tick(25)
    XCTAssertEqual(cues, ["start run"])
    XCTAssertEqual(engine.number("activeSeconds"), 0)
  }

  func testLiveRouteCuesAndZeroRemainder() {
    for distance in [2600.0, 4000.0] {
      var cues: [String] = []
      let snapshot: [String: Any] = ["sessionId": "route", "indoor": true, "locale": "de-DE",
        "steps": [["id": "warm", "goal": "time", "amount": 100.0],
                  ["id": "route", "goal": "distance", "displayName": "Locker", "amount": 2000.0,
                   "routeTotalMeters": 4000.0, "startCue": "Estimated 2 km"]]]
      let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { cues.append($0) })
      engine.state["countdown"] = 0.0
      engine.state["stepMeters"] = distance
      engine.state["distanceMeters"] = distance
      engine.tick(0); engine.tick(85)
      XCTAssertEqual(cues, ["Danach Locker bis 4 km."])
      cues.removeAll()
      engine.tick(100)
      if distance == 4000 {
        XCTAssertEqual(cues, ["goalReached"])
        XCTAssertTrue(engine.continuing)
      } else {
        XCTAssertEqual(engine.number("stepTargetAmount"), 1400)
        XCTAssertEqual(cues, ["Locker. Noch 1,4 km."])
        engine.state["stepMeters"] = 700.0
        engine.state["distanceMeters"] = 3300.0
        engine.tick(101)
        XCTAssertEqual(cues.last, "half. Locker. Noch 0,7 km.")
      }
    }
  }

  func testDelayedTickOnlyAnnouncesCurrentStep() {
    var cues: [String] = []
    let snapshot: [String: Any] = ["sessionId": "late", "indoor": true,
      "steps": [["id": "a", "goal": "time", "amount": 5.0, "startCue": "start a"],
                ["id": "b", "goal": "time", "amount": 5.0, "startCue": "start b"],
                ["id": "c", "goal": "time", "amount": 30.0, "startCue": "start c"]]]
    let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { cues.append($0) })
    engine.tick(0); engine.tick(16)
    XCTAssertEqual(cues, ["start c"])
    XCTAssertEqual((engine.state["results"] as? [[String: Any]])?.count, 2)
  }

  func testEarlyFinishBetweenSteps() {
    for t in [0.0, 5.0, 9.9, 10.0, 11.0] {
      let snapshot: [String: Any] = ["sessionId": "early", "indoor": true,
        "steps": [["id": "a", "goal": "time", "amount": 5.0], ["id": "b", "goal": "time", "amount": 5.0]]]
      let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { _ in })
      engine.state["countdown"] = 0.0
      engine.tick(0); engine.tick(t); engine.finish()
      XCTAssertEqual(engine.state["finishedEarly"] as? Bool, t < 10)
      if t == 5 {
        let results = engine.state["results"] as? [[String: Any]]
        XCTAssertEqual(results?.count, 1)
        XCTAssertEqual(results?.first?["partial"] as? Bool, false)
      }
    }
  }

  func testExtraRunningNeverImprovesPlannedCoverage() {
    let engine = gpsEngine { _ in }
    engine.tick(0)
    for t in 1...1800 {
      if t >= 240 { _ = engine.location(fix(speed: 2), now: Double(t)) }
      engine.tick(Double(t))
    }
    engine.finish()
    XCTAssertEqual(engine.number("plannedGpsCoveredSeconds"), 960, accuracy: 0.001)
    XCTAssertEqual(engine.number("gpsCoveredSeconds"), 1560, accuracy: 0.001)
  }

  func testSharedMeasurementContractV2() throws {
    guard #available(iOS 13.4, *) else { throw XCTSkip("Speed accuracy initializer requires iOS 13.4") }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bytes = try Data(contentsOf: root.appendingPathComponent("test/fixtures/gps_measurement_v2.json"))
    let document = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    for fixture in try XCTUnwrap(document["cases"] as? [[String: Any]]) {
      let engine = CardioEngine(CardioEngine.fresh(["sessionId": "replay", "indoor": false, "autoPause": false,
        "steps": [["id": "run", "goal": "distance", "amount": 1000.0, "movement": "run"]]]), speak: { _ in })
      engine.state["countdown"] = 0.0
      for p in fixture["samples"] as! [[String: Any]] {
        let received = (p["received"] as! NSNumber).doubleValue, measured = (p["time"] as! NSNumber).doubleValue
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: (p["lat"] as! NSNumber).doubleValue, longitude: (p["lon"] as! NSNumber).doubleValue),
          altitude: 0, horizontalAccuracy: (p["accuracy"] as! NSNumber).doubleValue, verticalAccuracy: 5,
          course: 0, courseAccuracy: 1, speed: (p["speed"] as? NSNumber)?.doubleValue ?? -1,
          speedAccuracy: (p["speedAccuracy"] as? NSNumber)?.doubleValue ?? -1, timestamp: Date())
        engine.tick(received); _ = engine.location(fix, now: measured, receivedAt: received)
      }
      XCTAssertGreaterThanOrEqual(engine.number("distanceMeters"), (fixture["minMeters"] as! NSNumber).doubleValue, fixture["name"] as! String)
      XCTAssertLessThanOrEqual(engine.number("distanceMeters"), (fixture["maxMeters"] as! NSNumber).doubleValue, fixture["name"] as! String)
      XCTAssertEqual(engine.state["paceQuality"] as? String, fixture["paceQuality"] as? String)
    }
  }
  func testDelayedTickAndLateGpsCrossing() {
    let snapshot: [String: Any] = ["sessionId": "mixed", "indoor": false, "autoPause": false,
      "steps": [["id": "time", "goal": "time", "amount": 5.0, "movement": "run"],
                ["id": "distance", "goal": "distance", "amount": 50.0, "movement": "run"]]]
    let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { _ in })
    engine.state["countdown"] = 0.0
    engine.tick(0)
    func fix(_ latitude: Double) -> CLLocation { CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 13),
      altitude: 0, horizontalAccuracy: 3, verticalAccuracy: 3, course: 0, speed: 2, timestamp: Date()) }
    _ = engine.location(fix(52), now: 0)
    engine.tick(10)
    _ = engine.location(fix(52.000179864), now: 10)
    XCTAssertEqual(engine.number("stepMeters"), 10, accuracy: 0.15)
    XCTAssertEqual(engine.number("activeSeconds"), 10, accuracy: 0.001)
    let results = engine.state["results"] as! [[String: Any]]
    XCTAssertEqual((results[0]["meters"] as! NSNumber).doubleValue, 10, accuracy: 0.15)
  }
  func testSharedPlatformReplay() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bytes = try Data(contentsOf: root.appendingPathComponent("test/fixtures/cardio_replay.json"))
    let document = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    for fixture in try XCTUnwrap(document["cases"] as? [[String: Any]]) {
      let snapshot: [String: Any] = ["version": 1, "sessionId": fixture["name"]!,
        "indoor": fixture["indoor"]!, "steps": fixture["steps"]!]
      let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { _ in })
      engine.state["countdown"] = 0.0
      for tick in try XCTUnwrap(fixture["ticks"] as? [Double]) { engine.tick(tick) }
      XCTAssertEqual(engine.state["status"] as? String, fixture["expectedStatus"] as? String)
      XCTAssertEqual(engine.number("activeSeconds"), (fixture["expectedSeconds"] as! NSNumber).doubleValue, accuracy: 0.001)
      XCTAssertEqual(engine.index, fixture["expectedIndex"] as? Int)
    }
  }

  func testEasyPaceCapNeverRequestsAcceleration() {
    for speed in [1.0, 4.0] {
      var cues: [String] = []
      let snapshot: [String: Any] = ["sessionId": "cap", "indoor": false, "autoPause": true,
        "messages": ["faster": "faster", "slower": "slower"],
        "steps": [["id": "easy", "goal": "time", "amount": 300.0, "movement": "run", "primaryTarget": "pace", "maxSpeed": 2.5, "minSpeed": 2.0, "intensity": "easy"]]]
      let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { cues.append($0) })
      engine.state["countdown"] = 0.0
      for second in 0...90 {
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 52 + Double(second) * speed / 111195, longitude: 13),
          altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: speed, timestamp: Date())
        _ = engine.location(fix, now: Double(second))
        engine.tick(Double(second))
      }
      XCTAssertEqual(cues.filter { $0 == "faster" }.count, 0)
      XCTAssertEqual(cues.filter { $0 == "slower" }.count, speed > 2.5 ? 1 : 0)
    }
  }

  func testStandingRecoveryDoesNotDisableNextRunAutoPause() {
    let snapshot: [String: Any] = ["sessionId": "rest", "indoor": false, "autoPause": true,
      "steps": [["id": "rest", "goal": "time", "amount": 15.0, "movement": "rest", "standingRecovery": true],
                ["id": "run", "goal": "time", "amount": 300.0, "movement": "run"]]]
    let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { _ in })
    engine.state["countdown"] = 0.0
    for second in 0...30 {
      let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 52, longitude: 13),
        altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 0, timestamp: Date())
      _ = engine.location(fix, now: Double(second))
      engine.tick(Double(second))
    }
    XCTAssertEqual(engine.state["status"] as? String, "paused")
    XCTAssertEqual((engine.state["results"] as? [[String: Any]])?.count, 1)
  }

  func testCardioTimeIntervalsRunWithoutFlutter() {
    let snapshot: [String: Any] = ["version": 1, "sessionId": "test", "indoor": true, "autoPause": true,
      "steps": [["id": "first", "goal": "time", "amount": 2.5], ["id": "second", "goal": "time", "amount": 2.5]]]
    let engine = CardioEngine(CardioEngine.fresh(snapshot), speak: { _ in })
    engine.state["countdown"] = 0.0
    for second in 0...6 { engine.tick(Double(second)) }
    XCTAssertEqual(engine.state["status"] as? String, "active")
    XCTAssertEqual(engine.state["goalReached"] as? Bool, true)
    XCTAssertEqual(engine.number("activeSeconds"), 6, accuracy: 0.001)
    XCTAssertEqual((engine.state["results"] as? [[String: Any]])?.count, 2)
  }

  func testCardioGpsLossDoesNotPauseOrAdvanceDistance() {
    let engine = CardioEngine(CardioEngine.fresh(["version": 1, "sessionId": "test", "indoor": false, "autoPause": true,
      "steps": [["id": "first", "goal": "distance", "amount": 100.0]]]), speak: { _ in })
    engine.state["countdown"] = 0.0
    for second in 0...30 { engine.tick(Double(second)) }
    XCTAssertEqual(engine.state["status"] as? String, "active")
    XCTAssertEqual(engine.state["gps"] as? String, "gpsLost")
    XCTAssertEqual(engine.number("distanceMeters"), 0)
  }

}
