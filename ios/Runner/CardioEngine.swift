import Foundation
import CoreLocation

/// Native reducer: no Dart timer, wall-clock deltas or network dependencies.
final class CardioEngine {
    var state: [String: Any]
    private let speak: (String) -> Void
    private var lastTick: Double?, stillSince: Double?, outsideSince: Double?
    private var outsideTooFast = false
    private var lastCorrection = -1000.0
    private let freshSeconds = 5.0
    private var coverageStart: Double?
    private var previous: (CLLocation, Double)?
    private var speeds: [(time: Double, value: Double, weight: Double)] = []
    private var positions: [(Double, Double)] = []
    private var measuredDistance = 0.0
    private var lastSample: Double?
    var steps: [[String: Any]] { state["steps"] as? [[String: Any]] ?? [] }
    var index: Int { (state["index"] as? NSNumber)?.intValue ?? 0 }
    var continuing: Bool { state["goalReached"] as? Bool == true }
    var current: [String: Any] { continuing ? ["id": "continuation", "displayName": message("continueEasy"),
        "movement": "run", "intensity": "easy", "primaryTarget": "effort"] : steps[index] }
    private func rule(_ key: String, _ fallback: Double) -> Double {
        ((state["trackingRules"] as? [String: Any])?[key] as? NSNumber)?.doubleValue ?? fallback
    }
    func number(_ key: String) -> Double { (state[key] as? NSNumber)?.doubleValue ?? 0 }
    private func amount() -> Double {
        let target = (current["routeTotalMeters"] as? NSNumber).map {
            max(0, $0.doubleValue - (number("distanceMeters") - number("stepMeters")))
        } ?? (current["amount"] as? NSNumber)?.doubleValue ?? 1
        state["stepTargetAmount"] = target
        return target
    }
    func message(_ key: String) -> String { (state["messages"] as? [String: String])?[key] ?? key }
    private var locale: String { state["locale"] as? String ?? "en" }
    private var german: Bool { locale.hasPrefix("de") }
    private func distanceText(_ meters: Double) -> String {
        let unit = (state["unitMeters"] as? NSNumber)?.doubleValue ?? 1000
        let format = NumberFormatter()
        format.locale = Locale(identifier: locale)
        format.numberStyle = .decimal
        format.maximumFractionDigits = 2
        format.usesGroupingSeparator = false
        let value = format.string(from: NSNumber(value: meters / unit)) ?? String(meters / unit)
        return "\(value) \(unit > 1500 ? "mi" : "km")"
    }
    // The final route step has an estimated length until the preceding
    // timed steps finish. Use the same live target as the progress indicator.
    private func routeCue(_ remaining: Double) -> String {
        let name = current["displayName"] as? String ?? ""
        return "\(name). \(german ? "Noch" : "Remaining") \(distanceText(remaining))."
    }
    private func nearCue(_ remaining: Double) -> String {
        if index + 1 < steps.count, let total = steps[index + 1]["routeTotalMeters"] as? NSNumber {
            let name = steps[index + 1]["displayName"] as? String ?? ""
            let distance = distanceText(total.doubleValue)
            return german ? "Danach \(name) bis \(distance)." : "Next, \(name) until \(distance)."
        }
        if current["routeTotalMeters"] is NSNumber { return routeCue(remaining) }
        return current["nearCue"] as? String ?? message("nearEnd")
    }
    private func cue(_ text: String, kind: String, priority: Int = 30, unique: Bool = true) {
        guard !text.isEmpty, state["audioEnabled"] as? Bool != false else { return }
        let id = "\(state["sessionId"] as? String ?? ""):\(index):\(kind)"
        var sent = state["cueIds"] as? [String] ?? []
        if unique && sent.contains(id) { return }
        if unique { sent.append(id); state["cueIds"] = sent }
        state["audioEvent"] = ["id": id, "index": index, "priority": priority, "status": state["status"] ?? "",
                               "expires": number("elapsedSeconds") + 8, "text": text]
        speak(text)
    }
    init(_ state: [String: Any], speak: @escaping (String) -> Void) { self.state = state; self.speak = speak }
    static func fresh(_ snapshot: [String: Any]) -> [String: Any] {
        snapshot.merging(["status": "active", "index": 0, "activeSeconds": 0.0, "elapsedSeconds": 0.0,
                          "distanceMeters": 0.0, "stepSeconds": 0.0, "stepMeters": 0.0, "countdown": 3.0,
                          "results": [[String: Any]](), "gps": "gpsWaiting", "sequence": -1]) { _, new in new }
    }
    func gpsUnavailable() {
        let announce = state["gps"] as? String == "gpsReady" &&
            state["status"] as? String == "active" && number("countdown") == 0
        coverageStart = nil
        previous = nil
        clearMotion()
        state["gps"] = "gpsLost"
        if announce { cue(message("gpsLost"), kind: "gpsLost", priority: 80, unique: false) }
    }
    // Use the crossing fix only. A pause, relaunch or unmute must not replay old splits.
    private func announceSplit(before: Double) {
        guard !continuing, state["sport"] as? String == "running", number("stepSeconds") >= 15 else { return }
        let miles = number("unitMeters") > 1500
        let unit = miles ? 1609.344 : 1000.0
        let count = Int(number("distanceMeters") / unit)
        guard count > Int(before / unit) else { return }
        let distance = current["goal"] as? String == "distance"
        let progress = number(distance ? "stepMeters" : "stepSeconds")
        let target = amount()
        if target - progress <= (distance ? 100 : 15) ||
            (state["half"] as? Bool != true && progress >= target / 2) { return }
        let elapsed = Int(number("activeSeconds").rounded())
        let minutes = elapsed / 60, seconds = elapsed % 60
        let label: String
        if german { label = miles ? (count == 1 ? "Meile" : "Meilen") : "Kilometer" }
        else { label = miles ? (count == 1 ? "mile" : "miles") : (count == 1 ? "kilometre" : "kilometres") }
        let minute = german ? (minutes == 1 ? "Minute" : "Minuten") : (minutes == 1 ? "minute" : "minutes")
        let second = german ? (seconds == 1 ? "Sekunde" : "Sekunden") : (seconds == 1 ? "second" : "seconds")
        var time: [String] = []
        if minutes > 0 { time.append("\(minutes) \(minute)") }
        if seconds > 0 { time.append("\(seconds) \(second)") }
        let title = german ? "Aktive Zeit" : "Active time"
        cue("\(count) \(label). \(title) \(time.joined(separator: " ")).", kind: "split:\(count)", unique: false)
    }
    private func clearMotion() {
        speeds = []; positions = []
        stillSince = nil; outsideSince = nil
        state.removeValue(forKey: "speed"); state["paceQuality"] = "uncertain"
    }
    func tick(_ now: Double) {
        var dt = lastTick.map { max(0, now - $0) } ?? 0
        lastTick = now
        if state["status"] as? String == "completed" { return }
        state["elapsedSeconds"] = number("elapsedSeconds") + dt
        let outdoors = state["indoor"] as? Bool != true
        var lostSignal = false
        if outdoors && (coverageStart == nil || lastSample.map({ now - $0 > freshSeconds }) != false) {
            lostSignal = state["gps"] as? String == "gpsReady"
            let waiting = lastSample == nil && state["gps"] as? String == "gpsWaiting" && number("elapsedSeconds") < 15
            if !waiting { state["gps"] = "gpsLost" }
            clearMotion()
        }
        guard state["status"] as? String == "active" else { return }
        let starting = number("countdown") > 0
        if starting {
            if outdoors && state["waitForGps"] as? Bool == true {
                guard state["gps"] as? String == "gpsReady", let since = coverageStart else { return }
                dt = min(dt, max(0, now - since))
            }
            let waiting = number("countdown")
            state["countdown"] = max(0, number("countdown") - dt)
            dt = max(0, dt - waiting)
            if number("countdown") > 0 { return }
            previous = nil
            clearMotion()
        }
        state["activeSeconds"] = number("activeSeconds") + dt
        if outdoors, let fix = lastSample, let since = coverageStart {
            let covered = max(0, min(now, fix + freshSeconds) - max(now - dt, since))
            state["gpsCoveredSeconds"] = number("gpsCoveredSeconds") + covered
        }
        state["stepSeconds"] = number("stepSeconds") + dt
        let oldIndex = index
        advance(deltaSeconds: dt, deltaMeters: 0, starting: starting, lostSignal: lostSignal)
        if starting || oldIndex != index { return }
        if lostSignal { cue(message("gpsLost"), kind: "gpsLost", priority: 80, unique: false); return }
        if continuing { return }
        let distance = current["goal"] as? String == "distance"
        let progress = number(distance ? "stepMeters" : "stepSeconds")
        let amount = amount()
        let near = distance ? 100.0 : 15.0
        if amount >= near * 3 && amount - progress <= near && state["near"] as? Bool != true {
            state["near"] = true; state["half"] = true
            cue(nearCue(amount - progress), kind: "near", priority: 50)
        } else if amount >= (distance ? 300 : 60) && progress >= amount / 2 && state["half"] as? Bool != true {
            state["half"] = true
            let half = current["routeTotalMeters"] is NSNumber
                ? "\(message("half")). \(routeCue(amount - progress))"
                : (current["halfCue"] as? String ?? message("half"))
            cue(half, kind: "half")
        } else {
            coach(now)
        }
    }
    func location(_ fix: CLLocation, now: Double, receivedAt: Double? = nil) -> [String: Any]? {
        let received = receivedAt ?? now
        guard state["status"] as? String != "completed", state["indoor"] as? Bool != true,
              fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 35, abs(fix.timestamp.timeIntervalSinceNow) <= 5,
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return nil }
        if received - now > 5 || now > received + 1 || (lastSample != nil && now <= lastSample!) { return nil }
        let sampleGap = lastSample.map { now - $0 } ?? 0
        let gap = previous.map { now - $0.1 } ?? 0
        let distance = previous.map { fix.distance(from: $0.0) } ?? 0
        let maximum = state["sport"] as? String == "cycling" ? 35.0 : 12.0
        if previous != nil && (gap <= 0 || (gap <= 15 && distance / gap > maximum)) { return nil }
        let reported = fix.speed.isFinite && fix.speed >= 0 && fix.speed <= maximum ? fix.speed : nil
        let resolved = previous == nil || gap > 15 || distance >= max(3, max(fix.horizontalAccuracy, previous?.0.horizontalAccuracy ?? 0) / 2)
        if resolved { previous = (fix, now) }
        if coverageStart == nil || sampleGap > freshSeconds {
            coverageStart = now
            clearMotion()
        }
        lastSample = now
        let measured = reported ?? (gap > 0 && gap <= 15 ? distance / gap : 0)
        let acceptedDistance = resolved && gap > 0 && gap <= 15 && measured >= 0.35 ? distance : 0
        measuredDistance += acceptedDistance
        let uncertainty = fix.speedAccuracy >= 0 && fix.speedAccuracy.isFinite ? fix.speedAccuracy : nil
        updatePace(now, dt: coverageStart == now ? 0 : sampleGap, reported: reported, uncertainty: uncertainty, accuracy: fix.horizontalAccuracy)
        state["motionSpeed"] = measured
        state["gps"] = "gpsReady"
        let wasActive = state["status"] as? String == "active"
        if state["status"] as? String == "paused" && state["autoPaused"] as? Bool == true && measured > 0.7 { resume() }
        let active = wasActive && state["status"] as? String == "active" && number("countdown") == 0
        if active && acceptedDistance > 0 {
            let currentSeconds = min(gap, number("stepSeconds"))
            var pastSeconds = gap - currentSeconds
            var results = state["results"] as? [[String: Any]] ?? []
            for i in results.indices.reversed() {
                if pastSeconds <= 0 { break }
                let seconds = min(pastSeconds, (results[i]["seconds"] as? NSNumber)?.doubleValue ?? 0)
                results[i]["meters"] = ((results[i]["meters"] as? NSNumber)?.doubleValue ?? 0) + distance * seconds / gap
                pastSeconds -= seconds
            }
            state["results"] = results
            let currentDistance = pastSeconds == gap ? distance : distance * currentSeconds / gap
            let before = number("distanceMeters")
            state["distanceMeters"] = before + distance
            state["stepMeters"] = number("stepMeters") + currentDistance
            advance(deltaSeconds: currentSeconds, deltaMeters: currentDistance)
            announceSplit(before: before)
        }
        // Only a sequence of fresh fixes is evidence of ten seconds of stillness.
        if active && state["autoPause"] as? Bool == true && current["standingRecovery"] as? Bool != true &&
            !["walk", "rest"].contains(current["movement"] as? String ?? "") && measured < 0.35 {
            if stillSince == nil || sampleGap > 3 { stillSince = now }
            if let since = stillSince, now - since >= 10 { pause(automatic: true) }
        } else { stillSince = nil }
        let seq = (state["sequence"] as? Int ?? -1) + 1; state["sequence"] = seq
        return ["sequence": seq, "timestamp": Int(fix.timestamp.timeIntervalSince1970 * 1000), "latitude": fix.coordinate.latitude,
                "longitude": fix.coordinate.longitude, "accuracy": fix.horizontalAccuracy, "speed": measured, "source": "phone_gps", "active": active, "gap": gap > 15,
                "measurementVersion": 2, "measuredAt": now, "receivedAt": received,
                "speedAccuracy": uncertainty.map { $0 as Any } ?? NSNull(), "acceptedMeters": acceptedDistance,
                "paceQuality": state["paceQuality"] ?? "uncertain"]
    }
    private func updatePace(_ now: Double, dt: Double, reported: Double?, uncertainty: Double?, accuracy: Double) {
        let window = rule("paceWindowSeconds", 15)
        let good = reported != nil && uncertainty != nil && uncertainty!.isFinite &&
            uncertainty! >= 0 && uncertainty! <= max(0.2, reported! * 0.15)
        if good { speeds.append((now, reported!, min(5, max(0.01, dt)))) }
        speeds.removeAll { now - $0.time > window }
        positions.append((now, measuredDistance))
        positions.removeAll { now - $0.0 > rule("positionWindowSeconds", 30) }
        let span = now - positions[0].0, meters = measuredDistance - positions[0].1
        let positional: Double? = span >= 20 && accuracy <= 15 && meters >= max(10, accuracy * 4) ? meters / span : nil
        let weight = speeds.reduce(0) { $0 + $1.weight }
        var estimate: Double?
        if good && weight >= min(5, window) {
            var accumulated = 0.0
            estimate = speeds.sorted { $0.value < $1.value }.first {
                accumulated += $0.weight; return accumulated >= weight / 2
            }?.value
        } else { estimate = positional }
        let inconsistent = estimate != nil && good && positional != nil &&
            abs(estimate! - positional!) > max(0.5, estimate! * 0.3)
        state["paceQuality"] = estimate != nil && !inconsistent ? "reliable" : "uncertain"
        if let estimate = estimate, !inconsistent { state["speed"] = estimate }
        else { state.removeValue(forKey: "speed") }
    }
    private func coach(_ now: Double) {
        guard !continuing, number("stepSeconds") >= rule("paceGraceSeconds", 30), state["gps"] as? String == "gpsReady",
              state["paceQuality"] as? String == "reliable", current["primaryTarget"] as? String == "pace" else { outsideSince = nil; return }
        let low = current["minSpeed"] as? Double, high = current["maxSpeed"] as? Double
        let speed = number("speed")
        if speed <= 0.35 { outsideSince = nil; return }
        let tolerance = rule("paceToleranceSecondsPerKm", 60)
        let fast = high.map { $0 > 0 && 1000 / speed < 1000 / $0 - tolerance } ?? false
        let checkMinimum = current["targetSource"] as? String == "manual" ||
            !["easy", "recovery"].contains(current["intensity"] as? String ?? "")
        let slow = checkMinimum && (low.map { $0 > 0 && 1000 / speed > 1000 / $0 + tolerance } ?? false)
        if !fast && !slow { outsideSince = nil; return }
        if outsideSince == nil || outsideTooFast != fast {
            outsideSince = now
            outsideTooFast = fast
        }
        if now - outsideSince! >= rule("paceSustainedSeconds", 20) && now - lastCorrection >= rule("paceCooldownSeconds", 90) {
            cue(message(fast ? "slower" : "faster"), kind: "pace", unique: false); lastCorrection = now; outsideSince = nil
        }
    }
    private func record(partial: Bool = false) {
        var results = state["results"] as? [[String: Any]] ?? []
        results.append(["id": current["id"] ?? "", "name": current["displayName"] ?? "", "index": index,
                        "seconds": number("stepSeconds"), "meters": number("stepMeters"), "partial": partial && !continuing, "continuation": continuing])
        state["results"] = results
    }
    private func advance(deltaSeconds: Double, deltaMeters: Double, starting: Bool = false, lostSignal: Bool = false) {
        let initialIndex = index
        var intervalSeconds = deltaSeconds, intervalMeters = deltaMeters
        while state["status"] as? String == "active" && !continuing {
            let step = current
            let progress = number(step["goal"] as? String == "distance" ? "stepMeters" : "stepSeconds")
            let amount = amount()
            if progress < amount {
                if starting || index != initialIndex {
                    let target = (step["routeTargetCue"] as? String).map { " \($0)." } ?? ""
                    let instruction = step["routeTotalMeters"] is NSNumber
                        ? routeCue(amount - progress) + target : (step["startCue"] as? String ?? "")
                    cue(lostSignal ? "\(instruction) \(message("gpsLost"))" : instruction, kind: "start", priority: 90)
                }
                return
            }
            let delta = step["goal"] as? String == "distance" ? intervalMeters : intervalSeconds
            let remaining = delta > 0 ? min(1, max(0, (progress - amount) / delta)) : 0
            let carrySeconds = intervalSeconds * remaining, carryMeters = intervalMeters * remaining
            state["stepSeconds"] = number("stepSeconds") - carrySeconds; state["stepMeters"] = number("stepMeters") - carryMeters
            record()
            if index + 1 >= steps.count {
                let extraCoverage = state["gps"] as? String == "gpsReady" ? carrySeconds : 0
                state["plannedGpsCoveredSeconds"] = max(0, min(number("activeSeconds") - carrySeconds, number("gpsCoveredSeconds") - extraCoverage))
                state["goalReached"] = true; state["plannedHadPause"] = state["hadPause"] as? Bool ?? false
                state["index"] = steps.count; state["stepSeconds"] = carrySeconds; state["stepMeters"] = carryMeters
                outsideSince = nil; stillSince = nil
                cue(message("goalReached"), kind: "goalReached", priority: 100); return
            }
            state["index"] = index + 1; state["stepSeconds"] = carrySeconds; state["stepMeters"] = carryMeters
            state["half"] = false; state["near"] = false; stillSince = nil; outsideSince = nil
            intervalSeconds = carrySeconds; intervalMeters = carryMeters
        }
    }
    func pause(automatic: Bool = false) {
        guard state["status"] as? String == "active" else { return }
        state["status"] = "paused"; state["autoPaused"] = automatic; state["hadPause"] = true; previous = nil
        cue(message("paused"), kind: "paused", priority: 100, unique: false)
    }
    func resume() {
        guard state["status"] as? String == "paused" else { return }
        state["status"] = "active"; state["autoPaused"] = false
        clearMotion(); previous = nil; lastTick = nil
        cue(message("resume"), kind: "resume", priority: 100, unique: false)
    }
    func finish() {
        if state["status"] as? String == "completed" { return }
        state["finishedEarly"] = !continuing
        if number("stepSeconds") > 0 || number("stepMeters") > 0 { record(partial: true) }
        complete()
    }
    private func complete() {
        state["status"] = "completed"; state["endedAt"] = Int(Date().timeIntervalSince1970 * 1000)
        cue(message("completed"), kind: "completed", priority: 100)
    }
}
