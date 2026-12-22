import Foundation

/// 실제 날짜나 모델이 제안한 시각을 사용하지 않는다. 사용자 지문을 저장할 때 한 번만 계산한다.
enum AIStoryClock {
    private static let numbers = ["한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7,
                                  "여덟": 8, "아홉": 9, "열": 10, "열한": 11, "열두": 12]
    private static let hour = #"(?:[0-9]{1,2}|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열한|열두|열)"#
    private static let clock = #"(?:(오전|오후|새벽|아침|저녁|밤|낮)\s*)?("# + hour + #")\s*(?::([0-5][0-9])|시(?:\s*(반|[0-5]?[0-9])분?)?)"#
    private static let period = #"(?:아침|새벽|오전|오후|점심|낮|저녁|밤|자정|정오)"#

    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// 헤더나 독립된 지문만 읽는다. "30분 뒤에 보자" 같은 약속이나 질문은 시계에 영향을 주지 않는다.
    static func cue(in text: String, from current: String, scene: Bool = false) -> String? {
        let line = String(text.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
        let marked = line.first.map { "(（[*【".contains($0) } ?? false
        let start = #"^[\(（\[\*【]?\s*"#
        let end = #"\s*(?:[)）\]\*】]|\n|$|[.。]\s*$)"#
        let boundary = (scene || marked) ? #"\s*(?:[,，.。)）\]\*】]|\n|$)"# : end
        let elapsed = #"(?:(\#(hour))\s*시간\s*)?(?:([0-9]{1,4})\s*분)?\s*(?:뒤|후|경과|(?:이|가)?\s*(?:지났다|흘렀다|지나고|흐르고))"#
        if let m = captures(start + elapsed + boundary, in: line) {
            let minutes = (Int(m[1]) ?? numbers[m[1]] ?? 0) * 60 + (Int(m[2]) ?? 0)
            if minutes > 0 { return advancing(current, by: minutes) }
        }
        let day = #"(?:다음\s*날|이튿날|하루\s*(?:후|뒤)|이틀\s*(?:후|뒤)|사흘\s*(?:후|뒤)|일주일\s*(?:후|뒤)|[0-9]{1,3}\s*일\s*(?:후|뒤))"#
        if let m = captures(start + "(" + day + #"(?:\s*(?:"# + clock + "|" + period + "))?)" + boundary, in: line) {
            return m[1]
        }
        if marked || scene {
            if let m = captures(start + "(" + clock + "|" + period + ")" + boundary, in: line),
               m[3].isEmpty || (Int(m[3]) ?? numbers[m[3]] ?? 24) < 24 { return m[1] }
        }
        if scene {
            if let m = captures(#"^(잠시 뒤|잠시 후|잠깐 뒤|잠깐 후)[,，.。 ]"#, in: line) { return m[1] }
            if let m = captures(#"(?:^|\s)("# + clock + #")(?=[.。,，]|$)"#, in: line) { return m[1] }
        }
        return nil
    }

    /// 모델이 행동 앞에 붙인 시간 점프만 걷어낸다. 약속과 실제 대사는 그대로 둔다.
    static func immediateAction(_ action: String) -> String {
        let lapse = #"(?:[0-9]{1,4}\s*분|\#(hour)\s*시간)\s*(?:뒤|후|(?:이|가)?\s*(?:흐르고|지나고|지났다|흘렀다))"#
        let prefix = #"^\s*(?:어느새\s*)?(?:"# + lapse + #"|다음\s*날\s*(?:아침|저녁|밤)?)\s*(?:[,，.。…]+\s*|\n+|$)"#
        return action.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
    }

    static func advancing(_ current: String, by minutes: Int) -> String {
        guard minutes > 0 else { return current }
        let value = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = captures(#"^(다음\s*날|[0-9]{1,5}일 뒤)\s+(.+)$"#, in: value)
        if let m = captures("^" + clock + "$", in: day?[2] ?? value),
           var h = Int(m[2]) ?? numbers[m[2]], h < 24 {
            let min = Int(m[3]) ?? Int(m[4]) ?? (m[4] == "반" ? 30 : 0)
            let hasPeriod = !m[1].isEmpty
            if hasPeriod && h <= 12 {
                h %= 12
                if ["오후", "저녁", "밤", "낮"].contains(m[1]) && !(m[1] == "밤" && h == 0) { h += 12 }
            }
            let total = h * 60 + min + minutes
            let priorDays = day.map { Int($0[1].prefix(while: { $0.isNumber })) ?? 1 } ?? 0
            let days = priorDays + total / 1440
            let prefix = days == 0 ? "" : (days == 1 ? "다음 날 " : "\(days)일 뒤 ")
            let hour = total / 60 % 24
            if hasPeriod {
                let label = hour < 12 ? "오전" : "오후"
                let fraction = total % 60 == 0 ? "" : " \(total % 60)분"
                return "\(prefix)\(label) \(hour % 12 == 0 ? 12 : hour % 12)시\(fraction)"
            }
            return prefix + String(format: "%02d:%02d", hour, total % 60)
        }
        // '늦은 저녁'처럼 분 단위 시각이 미정이면 임의의 기준 시각을 만들지 않는다.
        if let m = captures(#"^(?:(.*) · )?([0-9]+)분 뒤$"#, in: value), let elapsed = Int(m[2]),
           elapsed <= Int.max - minutes {
            return (m[1].isEmpty ? "" : m[1] + " · ") + "\(elapsed + minutes)분 뒤"
        }
        return (value.isEmpty ? "" : value + " · ") + "\(minutes)분 뒤"
    }
}

extension AIRoom {
    mutating func setOpeningTime() {
        guard usesStoryTime, state.time.isEmpty, let scene = romance?.scene,
              let initial = AIStoryClock.cue(in: scene, from: "", scene: true) else { return }
        var opening = state
        opening.time = initial
        world = opening
        if messages.first?.chapter == .opening { messages[0].worldAfter = opening }
    }

    /// 잘못 진행된 구버전 시각은 장면이나 관계를 되돌리지 않고 시계만 복구한다.
    var previousStoryTime: String? {
        let current = state.time
        let edits = Dictionary(grouping: historyEdits ?? [], by: \.count)
        for count in stride(from: messages.count, through: 0, by: -1) {
            for edit in (edits[count] ?? []).reversed() {
                if let time = edit.world?.time, !time.isEmpty, time != current { return time }
            }
            guard count > 0 else { break }
            let message = messages[count - 1]
            if let time = message.worldAfter?.time, !time.isEmpty, time != current { return time }
            if message.chapter?.isCut == true { break }
        }
        return nil
    }
}
