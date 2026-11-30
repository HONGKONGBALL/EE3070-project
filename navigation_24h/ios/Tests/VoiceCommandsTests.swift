import XCTest
@testable import NavigationProtocol

final class VoiceCommandsTests: XCTestCase {
    // The cases of the cane's own matcher (tests/test_wake_assistant.py): both must agree.
    func testWakePhraseIsFoundByItsSound() {
        let cases: [(String, String)] = [
            ("黑阿帕次", ""), ("嘿，阿帕次。", ""), ("嘿阿帕特", ""), ("黑阿帕斯", ""), ("阿怕是", ""), ("嘿 A P T", ""),
            ("黑暗帕次我想去最近的地铁站", "我想去最近的地铁站"),
            ("黑阿怕次，前面有什么？", "前面有什么?"),
            ("阿帕次带我去麦当劳", "带我去麦当劳"),
            ("Hey APT 我想去图书馆", "我想去图书馆"),
            ("K安帕我想去最近的地铁", "我想去最近的地铁"),
            ("安帕前面有什么", "前面有什么"),
            ("嗯，嘿阿帕次，第一个", "第一个"),
            ("黑怕次取消导航", "取消导航"),
            ("嘿阿帕可以走吗", "可以走吗"),
            ("嘿阿帕次可以走吗", "可以走吗"),
            ("嘿阿帕兹", ""), ("阿帕斯", ""), ("配阿帕兹", ""), ("阿怕吃", ""), ("阿婆吃", ""), ("阿特兹", ""), ("阿克斯", ""),
            ("你好阿帕斯", ""), ("HELLO 阿柏兹", ""), ("喂阿帕吃", ""),
            ("阿巴斯带我去麦当劳", "带我去麦当劳"),
            ("嘿阿八兹第一个", "第一个"),
            ("嘿阿伯子前面可以走吗", "前面可以走吗"),
            ("嘿阿兹前面可以走吗", "前面可以走吗"),
            ("嘿巴兹前面有什么", "前面有什么"),
            ("嘿阿发兹取消导航", "取消导航"),
            // 阿帕奇 is what a dictation recognizer writes for the phrase.
            ("嘿阿帕奇", ""), ("阿帕奇我想去最近的地铁站", "我想去最近的地铁站"), ("嘿，阿帕奇，还有多远", "还有多远"),
        ]
        for (text, rest) in cases {
            XCTAssertEqual(WakePhrase.request(in: text), rest, text)
        }
    }

    func testOrdinarySpeechIsNotTheWakePhrase() {
        let cases = [
            "", "我想去最近的地铁站", "阿姨怕吃辣椒", "他怕次", "前面有什么东西", "啊怕是不行的", "啊怕什么", "第一个",
            "黑色的帕子", "各位老师同学大家好", "害怕死了", "还安排了什么", "我饿怕了", "和阿爸去超市",
            "阿爸吃饭了吗", "阿姨您好", "啊不是吧", "啊不吃了", "嘿不是吧", "啊法子", "饿不死", "嘿包子好吃吗", "你好阿姨",
            "啊他吃了吗", "喂爸爸是我", "还不是因为你", "你好我想问一下", "啊八点了", "哈喽大家好",
            "前方约50米，右转进入文博路", "开始导航，去罗湖北，全程约1.1公里", "已到达目的地附近，导航结束",
        ]
        for text in cases {
            XCTAssertNil(WakePhrase.request(in: text), text)
        }
    }

    func testRequestsAreSorted() {
        XCTAssertEqual(VoiceRequest.parse("停止导航", language: .chinese), .stop)
        XCTAssertEqual(VoiceRequest.parse("取消导航吧。", language: .chinese), .stop)
        XCTAssertEqual(VoiceRequest.parse("不去了", language: .chinese), .stop)
        XCTAssertEqual(VoiceRequest.parse("还有多远啊", language: .chinese), .status)
        XCTAssertEqual(VoiceRequest.parse("离目的地还有多远", language: .chinese), .status)
        XCTAssertEqual(VoiceRequest.parse("还要走多久", language: .chinese), .status)
        XCTAssertEqual(VoiceRequest.parse("下一步怎么走", language: .chinese), .next)
        XCTAssertEqual(VoiceRequest.parse("接下来往哪走", language: .chinese), .next)
        XCTAssertEqual(VoiceRequest.parse("再说一遍", language: .chinese), .again)
        XCTAssertEqual(VoiceRequest.parse("没听清", language: .chinese), .again)
        XCTAssertEqual(VoiceRequest.parse("换一个", language: .chinese), .another)
        XCTAssertEqual(VoiceRequest.parse("我想去最近的地铁站", language: .chinese), .destination("我想去最近的地铁站"))
        XCTAssertEqual(VoiceRequest.parse("最近的地铁站怎么走", language: .chinese), .destination("最近的地铁站"))
        XCTAssertEqual(VoiceRequest.parse("导航去深圳北站", language: .chinese), .destination("深圳北站"))
        XCTAssertEqual(VoiceRequest.parse("带我去麦当劳。", language: .chinese), .destination("带我去麦当劳"))
        XCTAssertEqual(VoiceRequest.parse("嗯", language: .chinese), .unclear)
        XCTAssertEqual(VoiceRequest.parse("", language: .chinese), .unclear)
    }

    func testChoiceIsOnlyReadWhilePlacesAreOnOffer() {
        XCTAssertEqual(VoiceRequest.parse("第一个", choices: 3, language: .chinese), .choice(1))
        XCTAssertEqual(VoiceRequest.parse("就第二个吧", choices: 3, language: .chinese), .choice(2))
        XCTAssertEqual(VoiceRequest.parse("是第三家", choices: 3, language: .chinese), .choice(3))
        XCTAssertEqual(VoiceRequest.parse("2", choices: 3, language: .chinese), .choice(2))
        XCTAssertEqual(VoiceRequest.parse("最近的那个", choices: 3, language: .chinese), .choice(1))
        XCTAssertEqual(VoiceRequest.parse("算了", choices: 3, language: .chinese), .cancel)
        XCTAssertEqual(VoiceRequest.parse("都不是", choices: 3, language: .chinese), .cancel)
        // Out of range, or nothing on offer: it is then the name of a place.
        XCTAssertEqual(VoiceRequest.parse("第五个", choices: 3, language: .chinese), .destination("第五个"))
        XCTAssertEqual(VoiceRequest.parse("第一个", language: .chinese), .destination("第一个"))
        // A new place named instead of a number replaces the search.
        XCTAssertEqual(VoiceRequest.parse("去草埔地铁站", choices: 3, language: .chinese), .destination("去草埔地铁站"))
    }

    // MARK: English

    func testWakePhraseAsAnEnglishRecognizerWritesIt() {
        let cases: [(String, String)] = [
            ("Hey APT", ""), ("Hey, APT.", ""), ("hey apt take me to the nearest MTR station", "take me to the nearest MTR station"),
            ("Hey A P T, how far is it?", "how far is it?"), ("Hey A.P.T. stop navigation", "stop navigation"),
            ("APT, what's next", "what's next"), ("Hey a PT take me to Festival Walk", "take me to Festival Walk"),
            // The phrase said the Chinese way, as an English recognizer may hear it. Only after "hey".
            ("Hey a pots, where is the library", "where is the library"), ("Hey Apache", ""), ("Hey apart how far", "how far"),
        ]
        for (text, rest) in cases {
            XCTAssertEqual(WakePhrase.request(in: text), rest, text)
        }
        for text in ["Apart from that it is fine", "A part of the route is closed", "Take me to the nearest MTR station",
                     "Hey, how are you", "Hey there", "In about 50 metres, turn left onto Tat Chee Avenue",
                     "Starting navigation to Kowloon Tong Station", "Apache helicopters", "I am happy to help"] {
            XCTAssertNil(WakePhrase.request(in: text), text)
        }
    }

    func testEnglishRequestsAreSorted() {
        func parse(_ text: String, _ choices: Int = 0) -> VoiceRequest {
            VoiceRequest.parse(text, choices: choices, language: .english)
        }
        XCTAssertEqual(parse("Stop navigation."), .stop)
        XCTAssertEqual(parse("cancel the route"), .stop)
        XCTAssertEqual(parse("I don't want to go anymore"), .stop)
        XCTAssertEqual(parse("How far is it?"), .status)
        XCTAssertEqual(parse("how much further"), .status)
        XCTAssertEqual(parse("Are we there yet?"), .status)
        XCTAssertEqual(parse("What's the next turn?"), .next)
        XCTAssertEqual(parse("which way now"), .next)
        XCTAssertEqual(parse("Say that again"), .again)
        XCTAssertEqual(parse("Pardon?"), .again)
        XCTAssertEqual(parse("another one"), .another)
        XCTAssertEqual(parse("Take me to the nearest MTR station."), .destination("the nearest mtr station"))
        XCTAssertEqual(parse("I want to go to Festival Walk please"), .destination("festival walk"))
        XCTAssertEqual(parse("Where is the nearest toilet?"), .destination("the nearest toilet"))
        XCTAssertEqual(parse("McDonald's"), .destination("mcdonald's"))
        // A place is not mistaken for a question about the distance left.
        XCTAssertEqual(parse("How far is the nearest hospital"), .destination("how far is the nearest hospital"))
        XCTAssertEqual(parse("uh"), .destination("uh"))
        XCTAssertEqual(parse(""), .unclear)
        XCTAssertEqual(parse("?"), .unclear)
    }

    func testEnglishChoiceIsOnlyReadWhilePlacesAreOnOffer() {
        func parse(_ text: String, _ choices: Int = 0) -> VoiceRequest {
            VoiceRequest.parse(text, choices: choices, language: .english)
        }
        XCTAssertEqual(parse("the first one", 3), .choice(1))
        XCTAssertEqual(parse("Second.", 3), .choice(2))
        XCTAssertEqual(parse("number three please", 3), .choice(3))
        XCTAssertEqual(parse("I'll take the second one", 3), .choice(2))
        XCTAssertEqual(parse("2", 3), .choice(2))
        XCTAssertEqual(parse("the nearest one", 3), .choice(1))
        XCTAssertEqual(parse("never mind", 3), .cancel)
        XCTAssertEqual(parse("none of them", 3), .cancel)
        // Out of range, or nothing on offer: it is then a place, or a request to stop.
        XCTAssertEqual(parse("the fifth one", 3), .destination("the fifth one"))
        XCTAssertEqual(parse("the first one"), .destination("the first one"))
        XCTAssertEqual(parse("never mind"), .stop)
        XCTAssertEqual(parse("take me to Lok Fu station", 3), .destination("lok fu station"))
    }

    func testNearestIsRecognisedInBothLanguages() {
        XCTAssertTrue(VoiceRequest.asksForNearest("我想去最近的地铁站"))
        XCTAssertTrue(VoiceRequest.asksForNearest("Take me to the NEAREST MTR station"))
        XCTAssertTrue(VoiceRequest.asksForNearest("the closest toilet"))
        XCTAssertFalse(VoiceRequest.asksForNearest("take me to Festival Walk"))
    }
}
