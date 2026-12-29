import Foundation

/// 실제 날짜나 모델이 제안한 시각을 사용하지 않는다. 사용자 지문을 저장할 때 한 번만 계산한다.
enum AIStoryClock {
    private static let numbers = ["한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7,
                                  "여덟": 8, "아홉": 9, "열": 10, "열한": 11, "열두": 12]
    private static let hour = #"(?:[0-9]{1,2}|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열한|열두|열)"#
    private static let clock = #"(?:(오전|오후|새벽|아침|저녁|밤|낮)\s*)?("# + hour + #")\s*(?::([0-5][0-9])|시(?:\s*(반|[0-5]?[0-9])분?)?)"#
    private static let period = #"(?:아침|새벽|오전|오후|점심|낮|저녁|밤|자정|정오)"#
    private static let elapsedEnd = #"(?:뒤|후|경과|(?:이|가)?\s*(?:지난\s*(?:뒤|후)|흐른\s*(?:뒤|후)|지났다|흘렀다|지나고(?:\s*나서)?|흐르고|지나|흘러))"#
    private static let day = #"(?:다음\s*날|이튿날|(?:하루|하룻밤|이틀|사흘|나흘|닷새|일주일|[0-9]{1,3}\s*일)\s*"# + elapsedEnd + ")"
    private static let dayPrefix = try? NSRegularExpression(pattern: "^" + day + #"\s*(?:·\s*)?"#)
    private static let timeHint = try? NSRegularExpression(pattern: day + "|시간|분")

    struct Move {
        let time: String
        var days = 0
        var newScene = false
    }

    // 사용자가 정한 달력만 사용한다. 기기의 지역·타임존이나 현재 날짜는 계산에 관여하지 않는다.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    private static let stampPattern = try? NSRegularExpression(pattern:
        #"^(\d{4})\s*(?:년|[-./])\s*(\d{1,2})\s*(?:월|[-./])\s*(\d{1,2})\s*일?\s*(?:\(?[일월화수목금토](?:요일)?\)?)?\s*(.*)$"#)

    struct Stamp {
        let date: Date
        let clock: String

        init?(_ label: String) {
            let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.first?.isNumber == true, let match = stampPattern?.firstMatch(
                in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            func part(_ i: Int) -> String { (text as NSString).substring(with: match.range(at: i)) }
            guard let year = Int(part(1)), let month = Int(part(2)), let day = Int(part(3)),
                  let base = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.year, from: base) == year, calendar.component(.month, from: base) == month,
                  calendar.component(.day, from: base) == day else { return nil }
            let pieces = part(4).components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
            var local = pieces.first ?? ""
            var midnight = base
            // 1.8.2는 달력이 있으면 분을 더하지 않고 '· 90분 뒤'를 붙였다.
            // 날짜를 직접 고친 뒤 덧붙인 '· 다음날'은 이미 입력한 날짜보다 우선하지 않는다.
            for suffix in pieces.dropFirst() where !suffix.isEmpty {
                if let m = captures(#"^([0-9]{1,6})\s*분\s*(?:뒤|후)$"#, in: suffix), let delta = Int(m[1]) {
                    let move = advanceClock(local, by: delta)
                    midnight = calendar.date(byAdding: .day, value: move.days, to: midnight) ?? midnight
                    local = timeOfDay(move.time)
                } else if captures("^" + AIStoryClock.day + "$", in: suffix) == nil {
                    local += " · " + suffix
                }
            }
            date = midnight
            clock = local
        }

        func label(adding days: Int = 0, clock newClock: String? = nil) -> String {
            let value = calendar.date(byAdding: .day, value: days, to: date) ?? date
            let c = calendar.dateComponents([.year, .month, .day, .weekday], from: value)
            let weekday = ["일", "월", "화", "수", "목", "금", "토"][c.weekday! - 1]
            let local = newClock ?? clock
            return "\(c.year!)년 \(c.month!)월 \(c.day!)일 \(weekday)요일" + (local.isEmpty ? "" : " " + local)
        }

        func daysSince(_ earlier: Stamp) -> Int {
            calendar.dateComponents([.day], from: earlier.date, to: date).day ?? 0
        }
    }

    static func editedTime(_ label: String, from current: String) -> Move? {
        if let stamp = Stamp(label) {
            if stamp.clock.contains(":"), minutes(stamp.clock) == nil { return nil }
            let days = Stamp(current).map { stamp.daysSince($0) } ?? 0
            return Move(time: stamp.label(), days: days, newScene: days != 0)
        }
        if captures(#"^\d{4}\s*(?:년|[-./])"#, in: label) != nil { return nil }
        return move(in: label, from: current, scene: true)
    }

    static func minutes(_ label: String) -> Int? {
        if label == "정오" { return 720 }
        if label == "자정" { return 0 }
        guard let m = captures("^" + clock + "$", in: label),
              var h = Int(m[2]) ?? numbers[m[2]], h < 24 else { return nil }
        if !m[1].isEmpty && h <= 12 {
            h %= 12
            if ["오후", "저녁", "밤", "낮"].contains(m[1]) && !(m[1] == "밤" && h == 0) { h += 12 }
        }
        return h * 60 + (Int(m[3]) ?? Int(m[4]) ?? (m[4] == "반" ? 30 : 0))
    }

    static func clockLabel(_ minutes: Int) -> String {
        let h = minutes / 60
        return "\(h < 12 ? "오전" : "오후") \(h % 12 == 0 ? 12 : h % 12):" + String(format: "%02d", minutes % 60)
    }

    static func appointmentMinutes(in text: String) -> Int? {
        let pattern = "(?:" + clock + "|정오|자정)" + #"(?!간)"#
        guard let label = captures(pattern, in: text)?.first else { return nil }
        return minutes(label)
    }

    // 괄호 안에서 시간 지문과 행동이 쉼표 없이 이어지는 경우에도 첫 시간만 이동한다.
    private static func actionAfterDay(_ text: String) -> (cue: String, action: String)? {
        let pattern = #"^[\(（\[\*【]\s*("# + day + #"(?:\s*(?:"# + clock + "|" + period +
            #"))?)(?:\s*[,，]\s*|\s+)([^()（）\n?!？]{1,120})[)）\]\*】]"#
        let marked = text.first.map { "(（[*【".contains($0) } ?? false
        let line = marked ? text : "(\(text))"
        guard let parts = captures(pattern, in: line) else { return nil }
        return (parts[1], parts.last ?? "")
    }

    static func arrival(in text: String) -> String? {
        // 대사의 약속·질문과 괄호 안에서 실제 도착한 장소를 구분한다.
        var prefix = String(text.prefix(240))
        if let cue = actionAfterDay(prefix) { prefix = "(\(cue.action))" }
        let pattern = #"(?:^|\s|[)）])[(（\[*]\s*(?:[^()（）\n,]{1,45}[,，]\s*)?([가-힣A-Za-z0-9][가-힣A-Za-z0-9 ·]{0,35}?)(?:에|으로|로)\s*(?:도착한다|도착했다|도착했어|도착함|도착|들어선다|출근한다)\s*[.。]?\s*[)）\]*]"#
        return captures(pattern, in: prefix)?[1]
    }

    private static func dayCount(_ label: String) -> Int {
        if let n = Int(label.prefix(while: \.isNumber)) { return n }
        for (prefix, count) in [("이틀", 2), ("사흘", 3), ("나흘", 4), ("닷새", 5), ("일주일", 7)] {
            if label.hasPrefix(prefix) { return count }
        }
        return 1
    }

    // '다음 날'은 입력 시 한 번만 적용한다. 오늘 시각이나 기억에 반복해서 붙이지 않는다.
    static func timeOfDay(_ label: String) -> String {
        guard !label.isEmpty, let match = dayPrefix?.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
              let range = Range(match.range, in: label) else { return label }
        return String(label[range.upperBound...])
    }

    static func mayChangeDay(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.prefix(200).endIndex, in: text)
        return timeHint?.firstMatch(in: text, range: range) != nil
    }

    static func relativeDay(_ difference: Int) -> String {
        switch difference {
        case 0: "오늘"
        case 1: "어제"
        case 2: "이틀 전"
        case 3: "사흘 전"
        case 4...: "\(difference)일 전"
        default: "다른 시점"
        }
    }

    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { i in
            Range(match.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// 헤더나 독립된 지문만 읽는다. "30분 뒤에 보자" 같은 약속이나 질문은 시계에 영향을 주지 않는다.
    static func cue(in text: String, from current: String, scene: Bool = false) -> String? {
        move(in: text, from: current, scene: scene)?.time
    }

    static func move(in text: String, from current: String, scene: Bool = false) -> Move? {
        let line = String(text.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = captures(#"^[\(（\[\*【]?\s*([0-9]{4}[^)）\]\*】\n,，]*)(?:[)）\]\*】\n,，]|$)"#, in: line),
           let stamp = Stamp(m[1]), stamp.clock.isEmpty ||
            captures("^(?:" + clock + "|" + period + ")$", in: stamp.clock) != nil {
            guard let move = editedTime(m[1], from: current), move.days >= 0 else { return nil }
            return move
        }
        let base = Stamp(current)
        guard let move = relativeMove(in: text, from: base?.clock ?? current, scene: scene) else { return nil }
        guard let base else { return move }
        return Move(time: base.label(adding: move.days, clock: timeOfDay(move.time)), days: move.days, newScene: move.newScene)
    }

    private static func relativeMove(in text: String, from current: String, scene: Bool) -> Move? {
        let line = String(text.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
        let marked = line.first.map { "(（[*【".contains($0) } ?? false
        let start = #"^[\(（\[\*【]?\s*"#
        let end = #"\s*(?:[)）\]\*】]|\n|$|[.。]\s*$)"#
        let boundary = (scene || marked) ? #"\s*(?:[,，.。)）\]\*】]|\n|$)"# : end
        let elapsed = #"(?:(\#(hour))\s*시간\s*)?(?:([0-9]{1,4})\s*분|(반))?\s*"# + elapsedEnd
        if let m = captures(start + elapsed + boundary, in: line) {
            let minutes = (Int(m[1]) ?? numbers[m[1]] ?? 0) * 60 + (Int(m[2]) ?? (m[3].isEmpty ? 0 : 30))
            if minutes > 0 { return advanceClock(current, by: minutes) }
        }
        let dayStamp = "(" + day + #"(?:\s*(?:"# + clock + "|" + period + "))?)"
        let dayEnd = #"(?:이\s*(?:되었다|됐다|밝았다|되고|밝고))?"# + boundary
        var cue = captures(start + dayStamp + dayEnd, in: line)?[1]
        if cue == nil, let paired = actionAfterDay(line),
           captures(#"(?:약속|기억|상상|생각|계획|예정|떠올|기로\s*|다면|면\s)"#, in: paired.action) == nil,
           captures(#"(?:한다|했다|선다|온다|간다|연다|도착|출근|나선다|일어난다|만난다|감|옴|함)[.。]?\s*$"#, in: paired.action) != nil {
            cue = paired.cue
        }
        if let cue {
            let days = dayCount(cue)
            guard days > 0 else { return nil }
            // '하루 지나고'는 하루만큼, '다음 날 아침'은 명시한 시간대로 이동한다.
            let keepTime = timeOfDay(cue).isEmpty && !cue.hasPrefix("다음") && !cue.hasPrefix("이튿") &&
                !cue.hasPrefix("하룻밤") && minutes(timeOfDay(current)) != nil
            return Move(time: keepTime ? timeOfDay(current) : cue, days: days, newScene: true)
        }
        if marked || scene {
            if let m = captures(start + "(" + clock + "|" + period + ")" + boundary, in: line),
               m[3].isEmpty || (Int(m[3]) ?? numbers[m[3]] ?? 24) < 24 { return Move(time: m[1]) }
        }
        if scene {
            if let m = captures(#"^(잠시 뒤|잠시 후|잠깐 뒤|잠깐 후)[,，.。 ]"#, in: line) { return Move(time: m[1]) }
            if let m = captures(#"(?:^|\s)("# + clock + #")(?=[.。,，]|$)"#, in: line) { return Move(time: m[1]) }
        }
        return nil
    }

    /// 모델이 행동 앞에 붙인 시간 점프만 걷어낸다. 약속과 실제 대사는 그대로 둔다.
    static func immediateAction(_ action: String) -> String {
        let lapse = #"(?:[0-9]{1,4}\s*분|\#(hour)\s*시간)\s*(?:뒤|후|(?:이|가)?\s*(?:흐르고|지나고|지났다|흘렀다))"#
        let prefix = #"^\s*(?:어느새\s*)?(?:"# + lapse + "|" + day + #"\s*\#(period)?)\s*(?:[,，.。…]+\s*|\n+|$)"#
        return action.replacingOccurrences(of: prefix, with: "", options: .regularExpression)
    }

    static func advancing(_ current: String, by minutes: Int) -> String {
        advance(current, by: minutes).time
    }

    static func advance(_ current: String, by minutes: Int) -> Move {
        guard let base = Stamp(current) else { return advanceClock(current, by: minutes) }
        let move = advanceClock(base.clock, by: minutes)
        return Move(time: base.label(adding: move.days, clock: timeOfDay(move.time)), days: move.days, newScene: move.newScene)
    }

    private static func advanceClock(_ current: String, by minutes: Int) -> Move {
        guard minutes > 0, minutes < Int.max - 1440 else { return Move(time: current) }
        let value = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = timeOfDay(value)
        if let start = Self.minutes(local) {
            let hasPeriod = local.first?.isNumber != true
            let total = start + minutes
            let days = (local == value ? 0 : dayCount(value)) + total / 1440
            let prefix = days == 0 ? "" : (days == 1 ? "다음 날 " : "\(days)일 뒤 ")
            let hour = total / 60 % 24
            let time: String
            if hasPeriod && local.contains(":") {
                time = prefix + clockLabel(total % 1440)
            } else if hasPeriod {
                let label = hour < 12 ? "오전" : "오후"
                let fraction = total % 60 == 0 ? "" : " \(total % 60)분"
                time = "\(prefix)\(label) \(hour % 12 == 0 ? 12 : hour % 12)시\(fraction)"
            } else {
                time = prefix + String(format: "%02d:%02d", hour, total % 60)
            }
            // 23:58에서 5분 뒤는 다음 날짜지만 여전히 같은 자리다.
            return Move(time: time, days: total / 1440, newScene: total >= 1440 && minutes >= 360)
        }
        // '늦은 저녁'처럼 분 단위 시각이 미정이면 임의의 기준 시각을 만들지 않는다.
        var base = local
        var total = minutes
        if let m = captures(#"^(?:(.*) · )?([0-9]+)분 뒤$"#, in: local), let elapsed = Int(m[2]) {
            base = m[1]
            total += elapsed % 1440
        }
        if total % 1440 > 0 { base += (base.isEmpty ? "" : " · ") + "\(total % 1440)분 뒤" }
        return Move(time: base, days: total / 1440, newScene: total >= 1440)
    }
}

extension AIWorld {
    var day: Int { max(1, storyDay ?? 1) }
    var localTime: String { AIStoryClock.timeOfDay(time) }
    var storyStamp: String {
        let local = localTime
        return "\(day)일차" + (local.isEmpty ? "" : " · \(local)")
    }

    func relativeStamp(to currentDay: Int) -> String {
        AIStoryClock.relativeDay(currentDay - day) + " · " + storyStamp
    }

    mutating func moveClock(_ move: AIStoryClock.Move) {
        if move.newScene { resetScene() }
        if move.days != 0 { storyDay = max(1, day + move.days) }
        time = move.time
    }

    mutating func advanceMinutes(_ minutes: Int) {
        // 이미 저장한 '다음 날' 문구가 수동 시각 변경에서 다시 적용되지 않도록 정규화한다.
        let move = AIStoryClock.advance(localTime, by: minutes)
        moveClock(move)
        time = localTime
    }

    mutating func nextDay() {
        moveClock(.init(time: AIStoryClock.Stamp(time)?.label(adding: 1, clock: "") ?? "", days: 1, newScene: true))
    }

    mutating func arrive(at destination: String) {
        if place != destination && !place.hasSuffix(" " + destination) {
            place = destination
            actors.removeAll()
        }
    }

    // 직접 지정한 새 장소와 관계는 유지하고 어제의 장면에서 따라온 상태만 걷어낸다.
    mutating func applyTimeEdit(from old: Self) {
        guard time != old.time, day == old.day,
              let move = AIStoryClock.editedTime(time, from: old.time) else { return }
        time = move.time
        guard move.days != 0 else { return }
        storyDay = max(1, old.day + move.days)
        if move.newScene {
            if place == old.place { place = "" }
            actors = actors.filter { old.actors[$0.key] != $0.value }
        }
    }

    mutating func copyClock(from other: Self) {
        time = other.time
        storyDay = other.storyDay
    }

    func precedes(_ other: Self) -> Bool {
        if day != other.day { return day < other.day }
        let a = AIStoryClock.Stamp(time), b = AIStoryClock.Stamp(other.time)
        if let a, let b, a.date != b.date { return a.date < b.date }
        guard let start = AIStoryClock.minutes(a?.clock ?? localTime),
              let previous = AIStoryClock.minutes(b?.clock ?? other.localTime) else { return false }
        return start < previous
    }

    mutating func shiftDays(_ days: Int) {
        guard days > 0 else { return }
        let stamp = AIStoryClock.Stamp(time)
        let clock = stamp?.clock ?? localTime
        moveClock(.init(time: stamp?.label(adding: days) ?? clock, days: days, newScene: true))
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
    var previousStoryTime: String? { previousStoryMoment?.time }

    var previousStoryMoment: AIWorld? {
        let current = state
        func different(_ prior: AIWorld) -> Bool {
            prior.day != current.day || (!prior.time.isEmpty && prior.time != current.time)
        }
        let edits = Dictionary(grouping: historyEdits ?? [], by: \.count)
        for count in stride(from: messages.count, through: 0, by: -1) {
            for edit in (edits[count] ?? []).reversed() {
                if let prior = edit.world, different(prior) { return prior }
            }
            guard count > 0 else { break }
            let message = messages[count - 1]
            if let prior = message.worldAfter, different(prior) { return prior }
            if message.chapter?.isCut == true { break }
        }
        return nil
    }

    // 구버전에는 시각 문자열만 있다. 사용자 지문과 장면 전환을 한 번씩만 재생한다.
    // 반복된 AI 답장, 저장 날짜, 마지막 접속 시각으로 날짜를 추정하지 않는다.
    @discardableResult
    mutating func recoverStoryDays() -> Bool {
        guard usesStoryTime else { return false }
        let original = state
        if original.storyDay == nil { importLegacyClock() }
        let repaired = repairReplyClock()
        return repaired || original != state
    }

    // 답변은 극중 날짜를 바꿀 수 없다. 1.8.3에서 이미 잘못 저장한 후보까지 함께 고친다.
    // 사용자가 편집한 시각은 존중하고, 구버전의 섞인 장소가 남은 역행만 교정한다.
    private mutating func repairReplyClock() -> Bool {
        guard messages.count > 1 else { return false }
        let edits = historyEdits ?? []
        let byCount = Dictionary(grouping: edits.indices, by: { edits[$0].count })
        var repaired = false
        var staleDay: Int?
        for i in 1..<messages.count {
            guard let saved = messages[i].worldAfter, let previous = messages[i - 1].worldAfter else {
                staleDay = nil
                continue
            }
            let justEdited = byCount[i]?.contains {
                !edits[$0].beforeReply && edits[$0].world.map { $0.day != previous.day } == true
            } == true
            let changes = (byCount[i + 1] ?? []).filter { edits[$0].beforeReply && edits[$0].world != nil }
            if justEdited || changes.contains(where: { edits[$0].explicitClock == true }) ||
                messages[i].chapter != nil || saved.day >= previous.day {
                staleDay = nil
                continue
            }
            let reply = messages[i].author != nil
            let oldLocation = !previous.place.isEmpty && saved.place != previous.place &&
                saved.place.contains(previous.place) && i >= 2 &&
                messages[i - 2].worldAfter.map { !$0.place.isEmpty && saved.place.contains($0.place) } == true
            let followsBadAnswer = choices?.messageID == messages[i].id &&
                choices?.versions.contains(where: { $0.outOfScene == true }) == true
            guard (reply && (changes.isEmpty || oldLocation || followsBadAnswer)) || staleDay == saved.day else {
                staleDay = nil
                continue
            }
            staleDay = saved.day
            repaired = true
            var corrected = previous
            if !reply, let destination = AIStoryClock.arrival(in: messages[i].text) {
                corrected.arrive(at: destination)
            }
            if reply { messages[i].outOfScene = true }
            messages[i].worldAfter = corrected
            for j in changes { historyEdits?[j].world = previous }
            if var set = choices, set.messageID == messages[i].id {
                set.before = previous
                for index in set.versions.indices {
                    if set.versions[index].world.day < previous.day || index == set.selected {
                        set.versions[index].world = corrected
                        set.versions[index].outOfScene = true
                    }
                }
                choices = set
            }
            if i == messages.count - 1, byCount[i + 1]?.contains(where: {
                !edits[$0].beforeReply && edits[$0].world != nil
            }) != true { world = corrected }
        }
        return repaired
    }

    private mutating func importLegacyClock() {
        if messages.isEmpty {
            if let date = AIStoryClock.Stamp(state.time) { world?.time = date.label() }
            return
        }
        let history = historyEdits ?? []
        let edits = Dictionary(grouping: history.indices, by: { history[$0].count })
        var cursor = AIWorld()
        var stale: AIWorld?
        var lastStamp = ""
        var canonical = ""
        for i in 0...messages.count {
            for index in edits[i] ?? [] {
                guard var edit = historyEdits?[index].world else { continue }
                if edit.storyDay == nil {
                    edit.storyDay = cursor.storyDay
                    if edit.time != cursor.time && (cursor.time == cursor.localTime || AIStoryClock.Stamp(edit.time) != nil) {
                        edit.applyTimeEdit(from: cursor)
                    }
                    historyEdits?[index].world = edit
                }
                if edit.day != cursor.day { stale = cursor }
                else if edit.place != cursor.place { stale = nil }
                cursor = edit
            }
            guard i < messages.count else { break }
            let message = messages[i]
            if let snapshot = message.worldAfter, snapshot.storyDay != nil {
                cursor = snapshot
                stale = nil
                continue
            }
            var snapshot = message.worldAfter ?? AIWorld()
            snapshot.storyDay = cursor.storyDay
            if snapshot.time != lastStamp {
                lastStamp = snapshot.time
                canonical = AIStoryClock.Stamp(lastStamp)?.label() ?? lastStamp
            }
            snapshot.time = canonical
            let before = cursor
            if message.mine || message.chapter == .transition,
               AIStoryClock.mayChangeDay(message.text),
               let move = AIStoryClock.move(in: message.text, from: cursor.time, scene: message.chapter == .transition),
               move.days > 0 {
                snapshot.storyDay = cursor.day + move.days
                snapshot.time = move.time
                if move.newScene {
                    stale = cursor
                    snapshot.place = ""
                    snapshot.actors.removeAll()
                }
            } else if snapshot.time != cursor.time, let stamp = AIStoryClock.Stamp(snapshot.time),
                      let prior = AIStoryClock.Stamp(cursor.time), stamp.daysSince(prior) > 0 {
                snapshot.applyTimeEdit(from: cursor)
                stale = cursor
            } else if let old = stale {
                // 예전 앱이 다음 날의 답장에 그대로 복사한 상태만 제외한다.
                if snapshot.place == old.place { snapshot.place = cursor.place }
                if snapshot.time == old.time { snapshot.time = cursor.time }
                for (id, actor) in old.actors {
                    if snapshot.actors[id] == actor { snapshot.actors[id] = nil }
                }
                if message.mine, let destination = AIStoryClock.arrival(in: message.text) {
                    snapshot.arrive(at: destination)
                    snapshot.actors = cursor.actors
                }
                if message.author != nil {
                    // 구버전에서 두 장소를 한 줄로 합친 오답은 화면과 기록에 보존하되 다음 요청에서는 제외한다.
                    if !old.place.isEmpty, !cursor.place.isEmpty, !cursor.place.contains(old.place),
                       snapshot.place.contains(cursor.place), snapshot.place.contains(old.place) {
                        snapshot.place = cursor.place
                        snapshot.actors = cursor.actors
                        messages[i].outOfScene = true
                    }
                    stale = nil
                }
            }
            if snapshot.storyDay != nil || (message.worldAfter != nil && snapshot.time != message.worldAfter?.time) {
                messages[i].worldAfter = snapshot
            }
            if i == messages.count - 1, snapshot.storyDay != nil, var options = choices, options.messageID == message.id {
                options.before = before
                for index in options.versions.indices {
                    options.versions[index].world.copyClock(from: snapshot)
                    if index == options.selected {
                        options.versions[index].world = snapshot
                        options.versions[index].outOfScene = messages[i].outOfScene
                    }
                }
                choices = options
            }
            cursor = snapshot
        }
        if cursor.storyDay != nil { world = cursor }
        else if let stamp = AIStoryClock.Stamp(state.time) { world?.time = stamp.label() }
    }
}
