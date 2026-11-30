import Foundation

/// The spoken wake phrase "嘿，阿帕次" (Hey APT), found in a transcript by how it sounds.
///
/// A recognizer writes the phrase with whatever characters it likes (黑阿帕兹, 嘿阿巴斯, 阿帕奇),
/// so each character counts for the readings it can stand for. This is the matcher of the cane
/// (pi/cane/vision/wake_word.py, `spoken_wake`) with the same tables; keep the two in step.
enum WakePhrase {
    /// Given to the recognizer so that it prefers these spellings.
    static func hints(_ language: AppLanguage) -> [String] {
        language == .english ? ["Hey APT", "APT"] : ["阿帕次", "嘿阿帕次"]
    }

    /// "APT" as an English recognizer may write it when the letters are said one by one, or run
    /// together. The longer everyday words only count after "hey".
    private static let lettersSaid: Set<String> = ["apt", "apts", "appt", "aprt", "abt", "ept", "apd", "apte", "abtee", "aptee"]
    private static let soundsLike: Set<String> = ["apot", "apots", "apat", "apats", "apart", "aparts", "apache", "apatch",
                                                  "apods", "apod", "apatu", "apateu", "apate", "ahpots", "ahpot", "abbot",
                                                  "abbots", "upart", "apartment"]

    private static let readings: [(String, String)] = [
        // 嘿 and what it is taken for. "hei" are the ones that are rarely anything else.
        ("hey", "嘿黑嗨诶欸喂还孩海亥害骇哎唉哀埃挨矮艾碍爱"),
        ("hei", "嘿黑嗨诶欸喂"),
        // 阿. "an" leaves out 啊, which also opens ordinary sentences.
        ("a", "阿啊吖安暗"),
        ("an", "阿安暗"),
        ("pa", "帕怕趴啪爬琶葩"),
        // 帕 heard without its puff of air or with another vowel: ba, bo, po, pao, bao, bu, fa, pai.
        ("ba", "巴八吧把罢霸拔叭芭疤扒伯柏博波拨播薄脖勃泊婆坡破泼迫颇炮泡跑抛袍刨包宝保抱报饱爆堡不布步部补捕簿发法拍派排牌"),
        ("b", "巴八"),
        // 帕 heard as another stop.
        ("ta", "特他她它塔踏克可"),
        // 次: ci, si, te, ce, se, zi.
        ("ci", "次此刺词辞慈瓷磁雌赐疵茨斯思私司丝撕嘶死四肆寺嗣伺饲巳特册策侧测厕色涩瑟子字紫资姿滋咨兹淄孜籽滓渍"),
        ("chi", "吃痴持池迟尺赤翅斥齿耻士氏仕车"),
        // Further readings 次 is taken for. They also start many requests, so they only count as
        // the last syllable when nothing follows.
        ("ci?", "是事时十使市式试师失施湿诗识实石食史始世室视示适势释饰似逝誓侍拾矢驶柿"
            + "之只知指至直值制质治志支纸止织职植执址智置致枝汁脂七期其奇起气器汽弃棋旗骑齐妻欺漆启企"
            + "提题体替梯踢的得德这者折哲克可刻客课科自"),
        // 阿帕奇 is a word of its own, and the spelling a dictation recognizer reaches for.
        ("qi", "奇七期其起气器汽弃棋旗骑齐妻欺漆启企契"),
    ]
    private static let latin: [(String, Set<String>)] = [
        ("hey", ["hey", "hi", "hay", "hei", "hej", "hello", "helo", "halo"]),
        ("hei", ["hey", "hi", "hay", "hei", "hej", "hello", "helo", "halo"]),
        ("a", ["a", "ah", "r", "ar", "uh"]),
        ("pa", ["p", "pa", "pah", "par"]),
        ("ci", ["t", "ts", "s", "c", "te", "tz", "z"]),
        ("apt", ["apt", "apts", "apat", "apart", "appt", "apate", "apateu", "apatu", "apartment"]),
    ]
    private static let separators = Set(" \t，,。.！!？?、：:；;~～…—-")
    // Said instead of 嘿 by some users. The phrase may follow these two syllables.
    private static let greetings = ["你好", "您好", "哈喽", "哈罗", "哈啰", "哈尔"]

    private static func sounds(_ unit: String) -> Set<String> {
        if unit.unicodeScalars.allSatisfy(\.isASCII) {
            return Set(latin.filter { $0.1.contains(unit) }.map(\.0))
        }
        return Set(readings.filter { $0.1.contains(unit) }.map(\.0))
    }

    /// How many units from the start of the transcript the phrase takes when it begins at unit
    /// `start`, or 0. Each unit is the set of sounds it can stand for.
    private static func length(_ units: [Set<String>], _ words: [String], from start: Int) -> Int {
        func has(_ index: Int, _ name: String) -> Bool { index < units.count && units[index].contains(name) }
        func last(_ end: Int) -> Bool {
            has(end, "ci") || has(end, "chi") || (has(end, "ci?") && units.count == end + 1)
        }
        let hey = has(start, "hey"), hei = has(start, "hei")
        let at = hey ? start + 1 : start
        // "apart" and "apartment" are also how English sentences begin: those need "hey" in front.
        if has(at, "apt"), hey || lettersSaid.contains(words[at]) { return at + 1 }
        // Latin letters in up to three pieces: "A P T", "a PT", "a pots".
        for count in 1...3 where at + count <= words.count {
            let joined = words[at..<(at + count)].joined()
            guard joined.unicodeScalars.allSatisfy({ $0.isASCII }) else { break }
            if lettersSaid.contains(joined) || (hey && soundsLike.contains(joined)) { return at + count }
        }
        let a = has(at, "a"), strong = has(at, "an")
        if a, has(at + 1, "pa") {
            // 阿帕 alone is too little after a bare 啊: it also needs 嘿 in front or 次 behind.
            let tail = last(at + 2) || has(at + 2, "qi")
            return hey || tail || strong ? at + 2 + (tail ? 1 : 0) : 0
        }
        if a, has(at + 1, "ba") { return last(at + 2) && (strong || hey) ? at + 3 : 0 }
        if strong, has(at + 1, "ta") { return last(at + 2) ? at + 3 : 0 }
        if hei, has(start + 1, "an"), has(start + 2, "ci") || has(start + 2, "chi") {
            return start + 3  // 嘿阿兹: 帕 was swallowed
        }
        if hei, has(start + 1, "pa") || has(start + 1, "b"), has(start + 2, "ci") {
            return start + 3  // 嘿怕次, 嘿巴兹: 阿 ran into 嘿
        }
        return 0
    }

    /// What was said after the wake phrase at the start of a transcript: "" when nothing follows
    /// the phrase, nil when the transcript does not start with it.
    static func request(in transcript: String) -> String? {
        let text = Array(transcript.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines))
        var units: [Set<String>] = [], ends: [Int] = [], words: [String] = []
        var position = 0
        while position < text.count, units.count < 8 {
            var end = position + 1
            let character = text[position]
            if character.isASCII, character.isLetter {
                while end < text.count, text[end].isASCII, text[end].isLetter { end += 1 }
            } else if separators.contains(character) {
                position = end
                continue
            }
            let word = String(text[position..<end]).lowercased()
            words.append(word)
            units.append(sounds(word))
            ends.append(end)
            position = end
        }
        // One misheard syllable may come first (K安帕, 配阿帕兹), or a greeting of two.
        var taken = length(units, words, from: 0)
        if taken == 0 { taken = length(units, words, from: 1) }
        if taken == 0 {
            let compact = String(text.filter { !separators.contains($0) })
            if greetings.contains(where: compact.hasPrefix) { taken = length(units, words, from: 2) }
        }
        guard taken > 0 else { return nil }
        let rest = text[ends[taken - 1]...].drop { separators.contains($0) }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// What a spoken request asks of the phone's walking guidance.
enum VoiceRequest: Equatable {
    case stop
    /// How far is left.
    case status
    /// What the next turn is.
    case next
    /// Say the last instruction again.
    case again
    /// Another of the places found.
    case another
    /// One of the places just read out, counted from 1.
    case choice(Int)
    case cancel
    case destination(String)
    case unclear

    private static let digits: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
                                                   "1": 1, "2": 2, "3": 3, "4": 4, "5": 5]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    private static let englishOrdinals: [String: Int] = [
        "first": 1, "1st": 1, "one": 1, "1": 1, "second": 2, "2nd": 2, "two": 2, "2": 2, "third": 3, "3rd": 3,
        "three": 3, "3": 3, "fourth": 4, "4th": 4, "four": 4, "4": 4, "fifth": 5, "5th": 5, "five": 5, "5": 5]

    /// English wording for comparison: lower case, no punctuation, single spaces.
    private static func plain(_ spoken: String) -> String {
        let lowered = spoken.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "’", with: "'")
        return String(lowered.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }

    private static func parseEnglish(_ spoken: String, choices: Int) -> VoiceRequest {
        let text = plain(spoken)
        guard !text.isEmpty else { return .unclear }
        let lead = "(?:(?:i'll take|i will take|i want|i choose|i pick|choose|pick|take|go to|let's go to|option|number|the|to) )*"
        if choices > 0 {
            if matches(text, "cancel(?: it)?|never ?mind|forget it|none(?: of them)?|neither|no thanks") { return .cancel }
            if matches(text, lead + "(?:nearest|closest)(?: one)?(?: please)?") { return .choice(1) }
            let ordinal = lead + "(first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th|one|two|three|four|five|[1-5])"
                + "(?: one| place| option)?(?: please)?"
            if matches(text, ordinal),
               let number = text.split(separator: " ").compactMap({ englishOrdinals[String($0)] }).first,
               number <= choices {
                return .choice(number)
            }
        }
        if matches(text, "(?:please )?(?:stop|cancel|end|quit|exit|finish)(?: the)?(?: navigation| navigating| guidance| route| trip)?(?: please)?")
            || matches(text, "(?:i )?(?:don't|do not) want to go(?: anymore| there)?|never ?mind|forget it") {
            return .stop
        }
        if matches(text, "how (?:far|long)(?: (?:is it|is the destination|left|to go|now|away|more|will it take"
                   + "|until (?:we|i) arrive|do (?:we|i) have to walk))?"
                   + "|how much (?:further|farther|longer|is left)(?: is it| to go)?"
                   + "|(?:are we|am i) (?:there yet|close|nearly there|almost there)"
                   + "|distance (?:left|remaining|to go)|when (?:will|do) (?:we|i) (?:arrive|get there)") {
            return .status
        }
        if matches(text, "(?:what's|what is|whats)(?: the| my)? next(?: turn| step| instruction)?|what next"
                   + "|next (?:turn|step|instruction)|which way(?: now| do i go| should i go)?"
                   + "|where (?:do|should) i go(?: now| next)?|what (?:do|should) i do(?: now| next)?|where to(?: now)?") {
            return .next
        }
        if matches(text, "(?:please )?repeat(?: that| it| again)?(?: please)?|say (?:that |it )?again(?: please)?"
                   + "|come again|once more|once again|pardon(?: me)?|what did you say|what was that"
                   + "|i didn't (?:catch|hear|get) that") {
            return .again
        }
        if matches(text, "(?:another|a different|the other|different|next) (?:one|place)|not (?:that|this) one|something else") {
            return .another
        }
        // "take me to the library" and "where is the nearest toilet" are places with words around them.
        var place = text
        for pattern in ["^(?:please |can you |could you |hey )*(?:take me to|bring me to|guide me to|lead me to"
                        + "|navigate (?:me )?to|navigation to|directions to|route to|go to|head to|walk to"
                        + "|i (?:want|need|would like|wanna) to (?:go to|find)|i'd like to (?:go to|find)|find me|find"
                        + "|look for|search for|where is|where's|where are|how (?:do|can) i get to|let's go to) ",
                        " please$"] {
            place = place.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return place.count >= 2 ? .destination(place) : .unclear
    }

    /// Whether a request asks for the nearest of a kind, so that the first place found is taken.
    static func asksForNearest(_ spoken: String) -> Bool {
        spoken.contains("最近") || plain(spoken).range(of: "\\b(?:nearest|closest)\\b", options: .regularExpression) != nil
    }

    /// `choices` is how many places were just read out, 0 when none are on offer.
    static func parse(_ spoken: String, choices: Int = 0, language: AppLanguage = .current) -> VoiceRequest {
        if language == .english { return parseEnglish(spoken, choices: choices) }
        let text = spoken.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
        guard !text.isEmpty else { return .unclear }
        if choices > 0 {
            if matches(text, "(?:那就|就是|就|去|选|要|是|我选|我要|我去)?(?:取消|算了|都不是|都不要|不要了|不用了|不去了)(?:吧|了)?") {
                return .cancel
            }
            if matches(text, "(?:那就|就是|就|去|选|要|是|我选|我要|我去)?最近的(?:那个|那家|一个)?(?:吧)?") { return .choice(1) }
            let ordinal = "(?:那就|就是|就|去|选|要|是|我选|我要|我去)?第?([一二两三四五1-5])(?:个|家|项|号|处)?(?:吧|啊|呀)?"
            if matches(text, ordinal),
               let digit = text.first(where: { digits[$0] != nil }), let number = digits[digit], number <= choices {
                return .choice(number)
            }
        }
        if matches(text, "请?(?:帮我)?(?:停止|取消|结束|退出|关闭|关掉|停掉)(?:导航|引导|带路)?(?:吧|了)?") ||
            matches(text, "(?:我)?(?:不去了|不走了|不用导航了|不导航了|别导航了)(?:吧)?") {
            return .stop
        }
        if matches(text, "(?:我|我们|现在)?(?:离|距离|到)?(?:目的地|终点)?(?:还有多远|还有多久|还要走?多[久远]|还剩多[少远]|多久能?到|快到了吗|走到哪了|到哪了)[啊呀呢吗]?") {
            return .status
        }
        if matches(text, "(?:现在|那)?(?:下一步|接下来|然后)?(?:该)?(?:怎么走|往哪走|往哪边走|去哪|怎么办)[啊呀呢]?") ||
            matches(text, "下一步(?:呢|是什么)?") {
            return .next
        }
        if matches(text, "(?:请)?(?:再说一遍|再说一次|再讲一遍|重复一遍|重复一下|重复|重说|没听清|没听清楚|刚才说什么|你说什么)[啊呀呢吗]?") {
            return .again
        }
        if matches(text, "(?:那)?(?:换一个|换个|下一个|换一家|下一家|换下一个)(?:吧|呢)?") { return .another }
        // "最近的地铁站怎么走" and "导航去图书馆" are places with words around them.
        var place = text
        for pattern in ["^(?:请|麻烦)?(?:帮我|给我)?(?:导航到|导航去|导航)", "(?:怎么走|怎么去|在哪里|在哪儿|在哪|吧|呀|啊)$"] {
            place = place.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return place.count >= 2 ? .destination(place) : .unclear
    }
}
