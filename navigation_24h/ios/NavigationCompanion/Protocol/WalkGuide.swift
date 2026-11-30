import Foundation

/// A point on the ground. A route and the fixes matched against it must use the same frame.
struct WalkPoint: Equatable, Sendable {
    let lng: Double
    let lat: Double
}

enum WalkGeometry {
    private static let earth = 6_371_000.0
    private static let axis = 6_378_245.0
    private static let eccentricity = 0.00669342162296594323

    static func distance(_ a: WalkPoint, _ b: WalkPoint) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dp = p2 - p1, dl = (b.lng - a.lng) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earth * asin(min(1, sqrt(h)))
    }

    /// Compass bearing from a to b, 0 ..< 360.
    static func bearing(_ a: WalkPoint, _ b: WalkPoint) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dl = (b.lng - a.lng) * .pi / 180
        let y = sin(dl) * cos(p2), x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Signed difference from bearing a to bearing b, -180 ..< 180. Positive is clockwise.
    static func turn(from a: Double, to b: Double) -> Double {
        (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
    }

    /// Distance from p to the segment ab, and how far along ab the nearest point lies (0 ... 1).
    static func toSegment(_ p: WalkPoint, _ a: WalkPoint, _ b: WalkPoint) -> (distance: Double, fraction: Double) {
        let scale = cos(p.lat * .pi / 180)
        let ax = (a.lng - p.lng) * scale, ay = a.lat - p.lat
        let dx = (b.lng - a.lng) * scale, dy = b.lat - a.lat
        let squared = dx * dx + dy * dy
        let fraction = squared > 0 ? max(0, min(1, -(ax * dx + ay * dy) / squared)) : 0
        let nearest = WalkPoint(lng: a.lng + (b.lng - a.lng) * fraction, lat: a.lat + (b.lat - a.lat) * fraction)
        return (distance(p, nearest), fraction)
    }

    static func length(_ points: [WalkPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    /// The frame mainland map data is published in, from a satellite (WGS-84) position.
    /// Same transform as firmware/components/coordinates/gcj02.cpp.
    /// Adapted from wandergis/coordtransform, Copyright (c) 2015 记忆的残骸, MIT.
    static func shifted(_ point: WalkPoint) -> WalkPoint {
        let x = point.lng - 105, y = point.lat - 35
        var dLat = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        let high = (20 * sin(6 * x * .pi) + 20 * sin(2 * x * .pi)) * 2 / 3
        dLat += high
        dLat += (20 * sin(y * .pi) + 40 * sin(y / 3 * .pi)) * 2 / 3
        dLat += (160 * sin(y / 12 * .pi) + 320 * sin(y * .pi / 30)) * 2 / 3
        var dLng = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        dLng += high
        dLng += (20 * sin(x * .pi) + 40 * sin(x / 3 * .pi)) * 2 / 3
        dLng += (150 * sin(x / 12 * .pi) + 300 * sin(x / 30 * .pi)) * 2 / 3
        let radians = point.lat / 180 * .pi
        let magic = 1 - eccentricity * sin(radians) * sin(radians)
        let root = sqrt(magic)
        let lat = dLat * 180 / (axis * (1 - eccentricity) / (magic * root) * .pi)
        let lng = dLng * 180 / (axis / root * cos(radians) * .pi)
        return WalkPoint(lng: point.lng + lng, lat: point.lat + lat)
    }

    /// The satellite position that `shifted` maps onto point.
    static func unshifted(_ point: WalkPoint) -> WalkPoint {
        var estimate = point
        for _ in 0..<12 {
            let trial = shifted(estimate)
            let dLng = trial.lng - point.lng, dLat = trial.lat - point.lat
            estimate = WalkPoint(lng: estimate.lng - dLng, lat: estimate.lat - dLat)
            if abs(dLng) < 1e-11, abs(dLat) < 1e-11 { break }
        }
        return estimate
    }

    /// A distance the way it is said aloud: "50米", "330米", "1.2公里".
    static func spoken(_ metres: Double, _ language: AppLanguage = .chinese) -> String {
        if metres >= 950 {
            return String(format: language.pick("%.1f公里", "%.1f kilometres"), metres / 1000)
        }
        let rounded = metres >= 30 ? Int((metres / 10).rounded()) * 10 : max(5, Int((metres / 5).rounded()) * 5)
        return language.pick("\(rounded)米", "\(rounded) metres")
    }

    static func compass(_ bearing: Double, _ language: AppLanguage = .chinese) -> String {
        let index = Int((bearing + 22.5) / 45) % 8
        return language == .english
            ? ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][index]
            : ["北", "东北", "东", "东南", "南", "西南", "西", "西北"][index]
    }
}

/// One stretch of a walking route: walk along `points`, then do `instruction`.
struct WalkStep: Equatable, Sendable {
    let instruction: String
    let points: [WalkPoint]
}

struct WalkPrompt: Equatable, Sendable {
    enum Kind: String, Sendable { case start, ahead, now, onward, arrived, offRoute, turnAround }
    let kind: Kind
    let text: String
    var step: Int? = nil
}

/// Turn-by-turn guidance along one walking route, from position fixes alone.
///
/// The rules are those of the cane's own navigator (pi/cane/nav/navigator.py): a turn is announced
/// 50, 20 and 8 m before it, three fixes in a row more than 25 m from the route ask for a new
/// route, and 20 m walked back along the route is answered with "turn round".
struct WalkGuide {
    struct Settings: Sendable {
        var announce: [Double] = [50, 20, 8]
        var arrive = 12.0
        var offRoute = 25.0
        var offRouteFixes = 3
        var wrongWay = 20.0
        var maxAccuracy = 35.0
        /// A stretch this short is announced together with the turn before it: GPS cannot
        /// tell the two apart, so the second turn would otherwise go unsaid.
        var chain = 20.0
        /// After a turn, a stretch longer than this is introduced with its length.
        var onward = 80.0
    }

    /// The direction of the user's last stretch of travel. Carried over to a new route.
    struct Travel: Sendable {
        var from: WalkPoint?
        var bearing: Double?
    }

    struct Position: Equatable, Sendable {
        let step: Int
        let off: Double
        let toStepEnd: Double
        let along: Double
    }

    /// Travel shorter than this is within GPS error and says nothing about direction.
    private static let travelStep = 12.0
    /// A fix matched this far along from the last one is another pass of the route close by.
    private static let routeJump = 40.0

    let steps: [WalkStep]
    let settings: Settings
    let language: AppLanguage
    let length: Double
    private let stepStart: [Double]
    private let stepLength: [Double]
    private var announced = Set<Int>()
    private var offCount = 0
    private var backMetres = 0.0
    private(set) var position: Position?
    private(set) var travel: Travel
    private(set) var finished = false
    /// True once the user has left the route. The owner asks for a new one.
    private(set) var lost = false

    init?(steps: [WalkStep], settings: Settings = Settings(), travel: Travel = Travel(),
          language: AppLanguage = .current) {
        let usable = steps.filter { $0.points.count >= 2 && WalkGeometry.length($0.points) > 0.5 }
        guard !usable.isEmpty else { return nil }
        self.steps = usable
        self.settings = settings
        self.language = language
        self.travel = travel
        stepLength = usable.map { WalkGeometry.length($0.points) }
        var starts: [Double] = [], walked = 0.0
        for length in stepLength {
            starts.append(walked)
            walked += length
        }
        stepStart = starts
        length = walked
    }

    var end: WalkPoint { steps[steps.count - 1].points.last! }

    var remaining: Double? { position.map { max(0, length - $0.along) } }

    private var thresholds: [Double] { settings.announce.filter { $0.isFinite && $0 > 0 }.sorted() }

    private func say(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        language.pick(chinese(), english())
    }

    private func metres(_ distance: Double) -> String { WalkGeometry.spoken(distance, language) }

    /// The instruction of a stretch as part of a sentence: the map's English ones start with a capital.
    private func wording(_ step: Int) -> String {
        if step == steps.count - 1 { return say("到达目的地", "arrive at your destination") }
        let text = steps[step].instruction.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ".。")))
        if text.isEmpty { return say("继续前行", "continue straight") }
        return language == .english ? text.prefix(1).lowercased() + text.dropFirst() : text
    }

    /// The turn at the end of a stretch, with the next one when that follows at once.
    private func maneuver(_ step: Int) -> String {
        let next = step + 1
        guard next < steps.count, stepLength[next] <= settings.chain else { return wording(step) }
        return say("\(wording(step))，然后\(wording(next))", "\(wording(step)), then \(wording(next))")
    }

    /// A sentence of its own: with a capital in English.
    private func sentence(_ text: String) -> String {
        language == .english ? text.prefix(1).uppercased() + text.dropFirst() + "." : text + "。"
    }

    /// What to say when guidance starts, or when a new route replaces the one the user left.
    mutating func opening(destination: String, rerouted: Bool) -> [WalkPrompt] {
        var prompts: [WalkPrompt] = []
        let first = steps[0].points
        let ahead = first.dropFirst().first { WalkGeometry.distance(first[0], $0) >= 5 } ?? first[1]
        let heading = WalkGeometry.bearing(first[0], ahead)
        if rerouted {
            if let walked = travel.bearing, abs(WalkGeometry.turn(from: walked, to: heading)) > 120 {
                prompts.append(WalkPrompt(kind: .turnAround, text: say("请掉头。", "Please turn around.")))
            }
        } else {
            let minutes = max(1, Int((length / 1.2 / 60).rounded()))
            prompts.append(WalkPrompt(kind: .start, text: say(
                "开始导航，去\(destination)，全程约\(metres(length))，步行大约\(minutes)分钟。",
                "Starting navigation to \(destination), about \(metres(length)), around \(minutes) "
                    + (minutes == 1 ? "minute" : "minutes") + " on foot.")))
        }
        // A turn close by is announced within a few steps anyway. After leaving the route the
        // user is told at once, however close it is.
        if stepLength[0] > (thresholds.last ?? 0) * (rerouted ? 1 : 1.5) {
            let compass = WalkGeometry.compass(heading, language)
            let way = rerouted ? say("沿当前道路", "Follow this road for")
                : say("向\(compass)出发，", "Head \(compass) for")
            prompts.append(WalkPrompt(kind: .onward, text: say(
                "\(way)走约\(metres(stepLength[0]))，然后\(wording(0))。",
                "\(way) about \(metres(stepLength[0])), then \(wording(0))."), step: 0))
        } else if !rerouted {
            let compass = WalkGeometry.compass(heading, language)
            prompts.append(WalkPrompt(kind: .onward, text: say("向\(compass)出发。", "Head \(compass)."), step: 0))
        }
        return prompts
    }

    /// The answer to "what next": the coming turn and the distance left.
    func upcoming() -> String? {
        guard !finished, let position else { return nil }
        let last = position.step == steps.count - 1
        let turn = last ? wording(position.step) : maneuver(position.step)
        var text = say("前方约\(metres(position.toStepEnd))，\(turn)。",
                       "In about \(metres(position.toStepEnd)), \(turn).")
        if !last, let remaining {
            text += say("全程还剩约\(metres(remaining))。", " About \(metres(remaining)) left in total.")
        }
        return text
    }

    func locate(_ point: WalkPoint) -> Position {
        var best = Position(step: 0, off: .infinity, toStepEnd: 0, along: 0)
        for (index, step) in steps.enumerated() {
            let points = step.points
            for k in 0..<(points.count - 1) {
                let (distance, fraction) = WalkGeometry.toSegment(point, points[k], points[k + 1])
                guard distance < best.off else { continue }
                var left = WalkGeometry.distance(points[k], points[k + 1]) * (1 - fraction)
                left += WalkGeometry.length(Array(points[(k + 1)...]))
                best = Position(step: index, off: distance, toStepEnd: left,
                                along: stepStart[index] + stepLength[index] - left)
            }
        }
        return best
    }

    private mutating func travelled(_ point: WalkPoint) {
        guard let from = travel.from else {
            travel.from = point
            return
        }
        if WalkGeometry.distance(from, point) >= Self.travelStep {
            travel.bearing = WalkGeometry.bearing(from, point)
            travel.from = point
        }
    }

    /// True once the user has gone `wrongWay` metres back along the route. Distance from the route
    /// cannot show this: someone who sets off the wrong way down the right street stays on it.
    /// Steps forward cancel steps back twice over, so jitter while standing does not add up.
    private mutating func walkingBack(_ previous: Position?, _ now: Position) -> Bool {
        guard let previous else { return false }
        let moved = now.along - previous.along
        if abs(moved) > Self.routeJump {
            backMetres = 0
        } else if moved < 0 {
            backMetres -= moved
        } else {
            backMetres = max(0, backMetres - 2 * moved)
        }
        guard backMetres >= settings.wrongWay else { return false }
        backMetres = 0
        return true
    }

    mutating func update(_ point: WalkPoint, accuracy: Double) -> [WalkPrompt] {
        guard !finished, !lost, point.lng.isFinite, point.lat.isFinite,
              accuracy.isFinite, (0...settings.maxAccuracy).contains(accuracy) else { return [] }
        travelled(point)
        let now = locate(point)
        let previous = position
        position = now
        let lastStep = now.step == steps.count - 1
        // Near the end as the crow flies only counts when little of the route is left: a route may
        // pass its own end on a footbridge, with the stairs down still to come.
        let left = length - now.along
        if (WalkGeometry.distance(point, end) <= settings.arrive && left <= 3 * settings.arrive) ||
            (lastStep && now.toStepEnd <= settings.arrive && now.off <= settings.offRoute) {
            finished = true
            return [WalkPrompt(kind: .arrived, text: say("已到达目的地附近，导航结束。",
                                                         "You have arrived near your destination. Navigation ended."),
                               step: now.step)]
        }
        if now.off > settings.offRoute {
            offCount += 1
            guard offCount >= max(1, settings.offRouteFixes) else { return [] }
            lost = true
            return [WalkPrompt(kind: .offRoute, text: say("您已偏离路线，正在重新规划。",
                                                          "You are off the route. Replanning."), step: now.step)]
        }
        offCount = 0
        if walkingBack(previous, now) {
            return [WalkPrompt(kind: .turnAround, text: say("方向反了，请掉头。",
                                                            "You are going the wrong way. Please turn around."),
                               step: now.step)]
        }
        var prompts: [WalkPrompt] = []
        let due = thresholds.filter { now.toStepEnd <= $0 }
        if let nearest = due.first {
            guard !announced.contains(key(now.step, nearest)) else { return [] }
            due.forEach { announced.insert(key(now.step, $0)) }
            // "25 m ahead" is not followed by "20 m ahead" five steps later.
            thresholds.filter { $0 >= now.toStepEnd * 0.7 }.forEach { announced.insert(key(now.step, $0)) }
            if lastStep {
                // Arrival itself is said when the user gets there.
                if now.toStepEnd >= 15 {
                    prompts.append(WalkPrompt(kind: .ahead, text: say(
                        "前方约\(metres(now.toStepEnd))到达目的地。",
                        "In about \(metres(now.toStepEnd)), you will arrive at your destination."), step: now.step))
                }
            } else if now.toStepEnd >= 15 {
                let turn = nearest <= settings.chain ? maneuver(now.step) : wording(now.step)
                prompts.append(WalkPrompt(kind: .ahead, text: say(
                    "前方约\(metres(now.toStepEnd))，\(turn)。",
                    "In about \(metres(now.toStepEnd)), \(turn)."), step: now.step))
            } else {
                // Said without a distance, so once is enough for this stretch.
                thresholds.forEach { announced.insert(key(now.step, $0)) }
                prompts.append(WalkPrompt(kind: .now, text: sentence(maneuver(now.step)), step: now.step))
            }
        } else if let previous, now.step > previous.step, now.toStepEnd > settings.onward {
            let then = lastStep ? say("到达目的地", "to your destination")
                : say("然后\(wording(now.step))", "then \(wording(now.step))")
            prompts.append(WalkPrompt(kind: .onward, text: say(
                "继续走约\(metres(now.toStepEnd))，\(then)。",
                lastStep ? "Continue for about \(metres(now.toStepEnd)) \(then)."
                    : "Continue for about \(metres(now.toStepEnd)), \(then)."), step: now.step))
        }
        return prompts
    }

    private func key(_ step: Int, _ threshold: Double) -> Int { step * 100_000 + Int(threshold * 10) }
}
