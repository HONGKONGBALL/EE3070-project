import XCTest
@testable import NavigationProtocol

final class WalkGuideTests: XCTestCase {
    private let origin = WalkPoint(lng: 114.1100, lat: 22.5900)

    /// A point `east` and `north` metres from the origin.
    private func at(_ east: Double, _ north: Double) -> WalkPoint {
        WalkPoint(lng: origin.lng + east / (111_320 * cos(origin.lat * .pi / 180)), lat: origin.lat + north / 110_574)
    }

    /// 200 m east, turn left, 100 m north, turn right, 12 m east, then 60 m north to the door.
    private var route: [WalkStep] {
        [WalkStep(instruction: "路线导航开始", points: [at(0, 0)]),
         WalkStep(instruction: "左转进入红岗路", points: [at(0, 0), at(100, 0), at(200, 0)]),
         WalkStep(instruction: "右转", points: [at(200, 0), at(200, 100)]),
         WalkStep(instruction: "左转进入文博路", points: [at(200, 100), at(212, 100)]),
         WalkStep(instruction: "到达目的地", points: [at(212, 100), at(212, 160)])]
    }

    /// Walks the straight line between two points with one fix every `stride` metres.
    private func walk(_ guide: inout WalkGuide, from: (Double, Double), to: (Double, Double),
                      stride: Double = 1.3) -> [WalkPrompt] {
        let distance = hypot(to.0 - from.0, to.1 - from.1)
        var prompts: [WalkPrompt] = []
        var done = 0.0
        while done <= distance {
            let f = distance > 0 ? done / distance : 0
            prompts += guide.update(at(from.0 + (to.0 - from.0) * f, from.1 + (to.1 - from.1) * f), accuracy: 5)
            done += stride
        }
        return prompts
    }

    func testGeometryMatchesTheCane() {
        // Values from pi/cane/nav/coords.py for the same inputs.
        let a = WalkPoint(lng: 114.10590, lat: 22.58770), b = WalkPoint(lng: 114.1128496, lat: 22.5887434)
        XCTAssertEqual(WalkGeometry.distance(a, b), 722.8538524935715, accuracy: 0.01)
        XCTAssertEqual(WalkGeometry.bearing(a, b), 80.76251297644126, accuracy: 0.001)
        let shifted = WalkGeometry.shifted(a)
        XCTAssertEqual(shifted.lng, 114.11101959815763, accuracy: 1e-9)
        XCTAssertEqual(shifted.lat, 22.585021830133943, accuracy: 1e-9)
        let hongKong = WalkGeometry.shifted(WalkPoint(lng: 114.1728, lat: 22.3364))
        XCTAssertEqual(hongKong.lng, 114.17775892304563, accuracy: 1e-9)
        XCTAssertEqual(hongKong.lat, 22.333640730605843, accuracy: 1e-9)
        let back = WalkGeometry.unshifted(shifted)
        XCTAssertEqual(WalkGeometry.distance(back, a), 0, accuracy: 0.01)
    }

    func testDistancesAreSpokenInRoundFigures() {
        XCTAssertEqual(WalkGeometry.spoken(48.7), "50米")
        XCTAssertEqual(WalkGeometry.spoken(19.2), "20米")
        XCTAssertEqual(WalkGeometry.spoken(7), "5米")
        XCTAssertEqual(WalkGeometry.spoken(329), "330米")
        XCTAssertEqual(WalkGeometry.spoken(1127), "1.1公里")
        XCTAssertEqual(WalkGeometry.compass(80), "东")
        XCTAssertEqual(WalkGeometry.compass(350), "北")
    }

    func testOpeningGivesTheWayAndTheFirstTurn() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        XCTAssertEqual(guide.steps.count, 4)  // the empty first step carries no walking
        XCTAssertEqual(guide.length, 372, accuracy: 1)
        let said = guide.opening(destination: "罗湖北", rerouted: false).map(\.text)
        XCTAssertEqual(said, ["开始导航，去罗湖北，全程约370米，步行大约5分钟。",
                              "向东出发，走约200米，然后左转进入红岗路。"])
    }

    func testEveryTurnIsAnnouncedOnTheWay() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        var said = walk(&guide, from: (0, 0), to: (200, 0))
        XCTAssertEqual(said.map(\.text), ["前方约50米，左转进入红岗路。", "前方约20米，左转进入红岗路。", "左转进入红岗路。"])
        // The 12 m stretch after the next turn is too short to tell apart: both turns are said together.
        said = walk(&guide, from: (200, 0), to: (200, 100))
        XCTAssertEqual(said.map(\.text), ["继续走约100米，然后右转。", "前方约50米，右转。",
                                          "前方约20米，右转，然后左转进入文博路。", "右转，然后左转进入文博路。"])
        said = walk(&guide, from: (200, 100), to: (212, 100))
        XCTAssertEqual(said.map(\.text), ["左转进入文博路。"])
        said = walk(&guide, from: (212, 100), to: (212, 160))
        XCTAssertEqual(said.map(\.text), ["前方约50米到达目的地。", "前方约20米到达目的地。", "已到达目的地附近，导航结束。"])
        XCTAssertTrue(guide.finished)
        XCTAssertEqual(guide.update(at(212, 160), accuracy: 5), [])
    }

    func testPromptsCloseTogetherAreNotRepeated() {
        // A first stretch just over 50 m: the 50 m announcement follows at once, so the opening
        // only gives the way to set off.
        let short = [WalkStep(instruction: "左转", points: [at(0, 0), at(0, -53)]),
                     WalkStep(instruction: "到达目的地", points: [at(0, -53), at(26, -53)])]
        var guide = WalkGuide(steps: short, language: .chinese)!
        XCTAssertEqual(guide.opening(destination: "罗湖北", rerouted: false).map(\.text),
                       ["开始导航，去罗湖北，全程约80米，步行大约1分钟。", "向南出发。"])
        var said = walk(&guide, from: (0, 0), to: (0, -53))
        XCTAssertEqual(said.map(\.text), ["前方约50米，左转。", "前方约20米，左转。", "左转。"])
        // A last stretch of 26 m: "25 m ahead" is enough, "20 m ahead" does not follow.
        said = walk(&guide, from: (0, -53), to: (26, -53))
        XCTAssertEqual(said.map(\.text), ["前方约25米到达目的地。", "已到达目的地附近，导航结束。"])
    }

    func testNextTurnAndDistanceLeftCanBeAsked() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        XCTAssertNil(guide.upcoming())
        _ = guide.update(at(80, 0), accuracy: 5)
        XCTAssertEqual(guide.upcoming(), "前方约120米，左转进入红岗路。全程还剩约290米。")
        XCTAssertEqual(guide.remaining ?? 0, 292, accuracy: 1)
    }

    func testLeavingTheRouteAsksForANewOne() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        _ = walk(&guide, from: (0, 0), to: (200, 0))
        // Past the turn, straight on. 25 m off for three fixes in a row.
        let said = walk(&guide, from: (200, 0), to: (260, 0))
        XCTAssertEqual(said.map(\.kind), [.offRoute])
        XCTAssertTrue(guide.lost)
        XCTAssertEqual(guide.update(at(270, 0), accuracy: 5), [])

        // The new route leads back the way the user came: they are told to turn round first.
        let back = [WalkStep(instruction: "右转", points: [at(260, 0), at(200, 0)]),
                    WalkStep(instruction: "到达目的地", points: [at(200, 0), at(200, 100)])]
        var again = WalkGuide(steps: back, travel: guide.travel, language: .chinese)!
        XCTAssertEqual(again.opening(destination: "罗湖北", rerouted: true).map(\.text),
                       ["请掉头。", "沿当前道路走约60米，然后右转。"])
        // A new route straight ahead needs no turning round.
        let ahead = [WalkStep(instruction: "左转", points: [at(260, 0), at(360, 0)]),
                     WalkStep(instruction: "到达目的地", points: [at(360, 0), at(360, 100)])]
        var onward = WalkGuide(steps: ahead, travel: guide.travel, language: .chinese)!
        XCTAssertEqual(onward.opening(destination: "罗湖北", rerouted: true).map(\.text), ["沿当前道路走约100米，然后左转。"])
    }

    func testOneStrayFixDoesNotAskForANewRoute() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        _ = walk(&guide, from: (0, 0), to: (60, 0))
        XCTAssertEqual(guide.update(at(60, 300), accuracy: 5), [])
        XCTAssertEqual(guide.update(at(62, 0), accuracy: 5), [])
        XCTAssertFalse(guide.lost)
        // A fix the phone itself calls poor is left out altogether.
        XCTAssertEqual(guide.update(at(64, 300), accuracy: 80), [])
        XCTAssertEqual(guide.update(at(64, 300), accuracy: 80), [])
        XCTAssertEqual(guide.update(at(64, 300), accuracy: 80), [])
        XCTAssertFalse(guide.lost)
    }

    func testWalkingBackAlongTheRouteIsAnsweredWithTurnRound() {
        var guide = WalkGuide(steps: route, language: .chinese)!
        _ = walk(&guide, from: (0, 0), to: (100, 0))
        let said = walk(&guide, from: (100, 0), to: (60, 0))
        XCTAssertEqual(said.map(\.text), ["方向反了，请掉头。"])
        // Standing still with a jittering position is not walking back.
        var still = WalkGuide(steps: route, language: .chinese)!
        _ = walk(&still, from: (0, 0), to: (100, 0))
        var prompts: [WalkPrompt] = []
        for index in 0..<120 {
            prompts += still.update(at(100 + (index % 2 == 0 ? -4 : 4), index % 3 == 0 ? 3 : -3), accuracy: 8)
        }
        XCTAssertEqual(prompts, [])
    }

    func testRouteWithoutWalkingIsRefused() {
        XCTAssertNil(WalkGuide(steps: []))
        XCTAssertNil(WalkGuide(steps: [WalkStep(instruction: "路线导航开始", points: [at(0, 0)])]))
    }

    // MARK: English

    /// The same route with the instructions Apple Maps gives in English.
    private var englishRoute: [WalkStep] {
        [WalkStep(instruction: "Proceed to the route", points: [at(0, 0)]),
         WalkStep(instruction: "Turn left onto Hung Kong Road", points: [at(0, 0), at(100, 0), at(200, 0)]),
         WalkStep(instruction: "Take a right", points: [at(200, 0), at(200, 100)]),
         WalkStep(instruction: "Turn left onto Man Pok Road.", points: [at(200, 100), at(212, 100)]),
         WalkStep(instruction: "The destination is on your left", points: [at(212, 100), at(212, 160)])]
    }

    func testEnglishGuidanceFromStartToArrival() {
        var guide = WalkGuide(steps: englishRoute, language: .english)!
        XCTAssertEqual(guide.opening(destination: "Lo Wu North", rerouted: false).map(\.text), [
            "Starting navigation to Lo Wu North, about 370 metres, around 5 minutes on foot.",
            "Head east for about 200 metres, then turn left onto Hung Kong Road."])
        var said = walk(&guide, from: (0, 0), to: (200, 0))
        XCTAssertEqual(said.map(\.text), ["In about 50 metres, turn left onto Hung Kong Road.",
                                          "In about 20 metres, turn left onto Hung Kong Road.",
                                          "Turn left onto Hung Kong Road."])
        said = walk(&guide, from: (200, 0), to: (200, 100))
        XCTAssertEqual(said.map(\.text), ["Continue for about 100 metres, then take a right.",
                                          "In about 50 metres, take a right.",
                                          "In about 20 metres, take a right, then turn left onto Man Pok Road.",
                                          "Take a right, then turn left onto Man Pok Road."])
        XCTAssertEqual(guide.upcoming(), "In about 5 metres, take a right, then turn left onto Man Pok Road. "
                       + "About 70 metres left in total.")
        said = walk(&guide, from: (200, 100), to: (212, 100))
        XCTAssertEqual(said.map(\.text), ["Turn left onto Man Pok Road."])
        said = walk(&guide, from: (212, 100), to: (212, 160))
        XCTAssertEqual(said.map(\.text), ["In about 50 metres, you will arrive at your destination.",
                                          "In about 20 metres, you will arrive at your destination.",
                                          "You have arrived near your destination. Navigation ended."])
    }

    func testEnglishWrongWayAndNewRoute() {
        var guide = WalkGuide(steps: englishRoute, language: .english)!
        _ = walk(&guide, from: (0, 0), to: (100, 0))
        XCTAssertEqual(walk(&guide, from: (100, 0), to: (60, 0)).map(\.text), ["You are going the wrong way. Please turn around."])
        var off = WalkGuide(steps: englishRoute, language: .english)!
        _ = walk(&off, from: (0, 0), to: (200, 0))
        XCTAssertEqual(walk(&off, from: (200, 0), to: (260, 0)).map(\.text), ["You are off the route. Replanning."])
        let back = [WalkStep(instruction: "Take a right", points: [at(260, 0), at(200, 0)]),
                    WalkStep(instruction: "Arrive", points: [at(200, 0), at(200, 100)])]
        var again = WalkGuide(steps: back, travel: off.travel, language: .english)!
        XCTAssertEqual(again.opening(destination: "Lo Wu North", rerouted: true).map(\.text),
                       ["Please turn around.", "Follow this road for about 60 metres, then take a right."])
        XCTAssertEqual(WalkGeometry.spoken(1127, .english), "1.1 kilometres")
        XCTAssertEqual(WalkGeometry.spoken(7, .english), "5 metres")
        XCTAssertEqual(WalkGeometry.compass(200, .english), "south")
    }

    func testPassingCloseToTheEndIsNotArrival() {
        // Along a footbridge for 100 m, down the stairs, then 50 m back underneath it: the end lies
        // 8 m from the middle of the bridge.
        let steps = [WalkStep(instruction: "Walk down the stairs on the left", points: [at(0, 0), at(100, 0)]),
                     WalkStep(instruction: "Arrive", points: [at(100, 0), at(100, 8), at(50, 8)])]
        var guide = WalkGuide(steps: steps, language: .english)!
        var said = walk(&guide, from: (0, 0), to: (100, 0))
        XCTAssertFalse(guide.finished)
        XCTAssertEqual(said.map(\.text), ["In about 50 metres, walk down the stairs on the left.",
                                          "In about 20 metres, walk down the stairs on the left.",
                                          "Walk down the stairs on the left."])
        said = walk(&guide, from: (100, 0), to: (100, 8)) + walk(&guide, from: (100, 8), to: (50, 8))
        XCTAssertEqual(said.last?.text, "You have arrived near your destination. Navigation ended.")
        XCTAssertTrue(guide.finished)
    }
}
