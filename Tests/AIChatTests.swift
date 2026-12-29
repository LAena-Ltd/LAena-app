import Foundation

// macOS에서 실행하는 오프라인 검사. 네트워크와 실제 키체인을 사용하지 않는다.
private actor MockChat {
    var turns: [AITurn] = []
    func reply(_ turn: AITurn) async throws -> AIResponse {
        turns.append(turn)
        if turn.messages.last?.text == "거부" { throw AIChatFailure.rejected }
        if turn.messages.last?.text == "실패" { throw AIChatFailure.quota }
        if turn.messages.last?.text == "취소" { try? await Task.sleep(for: .seconds(3)) }
        return AIResponse(replies: [AIReply(profile: turn.speakers[0], text: "좋아!")])
    }
}

/// 요약과 추천도 네트워크로 나가지 않게 한다. 요약이 없으면 기존처럼 새 장면만 전송한다.
private let offline: AIChatStore.Assistant = { _, _ in throw AIChatFailure.quota }

private actor MockAssistant {
    var items: [AIAssist] = []
    var recap: Result<String, AIChatFailure> = .success("도진과 토요일에 식당에서 만나기로 했다.")
    var replies: Result<[String], AIChatFailure> = .success(["좋아", "같이 가자", "조금 천천히"])
    func set(recap: Result<String, AIChatFailure>) { self.recap = recap }
    func set(replies: Result<[String], AIChatFailure>) { self.replies = replies }
    func answer(_ item: AIAssist) throws -> [String] {
        items.append(item)
        switch item {
        case .recap: return [try recap.get()]
        case .replies: return try replies.get()
        }
    }
}

@main
struct AIChatTests {
    static func payload(_ text: String) throws -> Data {
        let links = [["web": ["uri": "https://example.org/", "title": "예시"]],
                     ["web": ["uri": "https://example.org/", "title": "중복"]],
                     ["web": ["uri": "file:///secret", "title": "로컬"]]]
        let metadata: [String: Any] = ["groundingChunks": links, "searchEntryPoint": ["renderedContent": "<div>Search</div>"]]
        let parts: [[String: Any]] = [["thought": true, "text": "hidden"], ["text": text]]
        let candidate: [String: Any] = ["content": ["parts": parts], "groundingMetadata": metadata]
        return try JSONSerialization.data(withJSONObject: ["candidates": [candidate]])
    }

    @MainActor
    static func main() async throws {
        try storyLife()
        try await presence()
        try await appointments()
        try await scheduledContact()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = MockChat()
        let app = AIChatStore(directory: directory, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let group = app.archive.rooms[0]
        let people = app.members(group)
        var p = AIProfile(name: "별", handle: "별", persona: "차분하게", knowledge: "바다")
        try app.storeProfile(p, photo: Data([1]))
        p = app.profile(p.id)!
        let avatar = AITurn.file(p.avatar!, at: directory)
        precondition(FileManager.default.fileExists(atPath: avatar.path))
        let solo = AIRoom(members: [p.id], search: false)
        try app.storeRoom(solo)
        var expanded = group
        expanded.members.append(p.id)
        expanded.limit = 100
        try app.storeRoom(expanded)
        for i in 0..<36 {
            var message = AIMessage(name: "나", text: "질문 \(i)")
            if i > 32 {
                let id = UUID()
                try Data([UInt8(i)]).write(to: AITurn.file(id, at: directory))
                message.photo = id
            }
            expanded.messages.append(message)
        }
        func build(_ room: AIRoom, continuing: Bool = false) -> AITurn {
            AITurn(room: room, members: app.members(room), user: "나", model: "gemini-3.8-flash",
                   directory: directory, continuing: continuing)
        }
        let turn = build(expanded)
        precondition(turn.messages.count == 32 && turn.limit == 3 && turn.speakers.count == 4)
        let request = try AIGemini.makeRequest(turn, key: "secret-test-key")
        precondition(request.value(forHTTPHeaderField: "x-goog-api-key") == "secret-test-key")
        precondition(request.url!.host() == "generativelanguage.googleapis.com" && request.url!.query == nil)
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(!body.contains("secret-test-key") && body.contains("googleSearch") && body.contains("responseJsonSchema"))
        precondition(body.components(separatedBy: "inlineData").count == 3 && body.contains("바다"))
        let lines = """
        [{"speaker":"other","text":"?"},{"speaker":"luka","text":"첫째"},{"speaker":"luka","text":"중복"},
         {"speaker":"haru","text":"둘째"},{"speaker":"soi","text":"셋째"},{"speaker":"별","text":"넷째"}]
        """
        let reply = try AIGemini.parse(payload(lines), status: 200, turn: turn)
        precondition(reply.replies.map(\.text) == ["첫째", "둘째", "셋째"])
        precondition(reply.references?.sources.count == 1 && reply.references?.suggestions != nil)
        expanded.messages.append(AIMessage(name: "나", text: "안녕 @별!"))
        let mention = build(expanded)
        precondition(mention.speakers.map(\.id) == [p.id] && build(expanded, continuing: true).speakers.count == 4)
        let single = try AIGemini.parse(payload("안녕!"), status: 200, turn: mention)
        precondition(single.replies[0].profile.id == p.id && single.replies[0].text == "안녕!")
        let soloRequest = try AIGemini.makeRequest(build(solo), key: "mock")
        let soloBody = String(decoding: soloRequest.httpBody!, as: UTF8.self)
        precondition(!soloBody.contains("googleSearch") && !soloBody.contains("responseJsonSchema") && !soloBody.contains("하루"))
        do { _ = try AIGemini.parse(payload("[]"), status: 200, turn: turn); fatalError() }
        catch AIChatFailure.empty {}
        do { _ = try AIGemini.parse(Data(), status: 429, turn: turn); fatalError() }
        catch AIChatFailure.quota {}
        print("PASS 프로필·초대 / 사진·키·검색 / 맥락 제한 / 발화자·중복·출처 검사")

        let id = group.id
        precondition(app.room(id)!.messages.map(\.text) == ["별님이 초대되었습니다."])
        precondition(app.send("첫 번째", photo: Data([4, 5]), to: id))
        precondition(app.send("@LUKA, 반가워", photo: nil, to: id))
        precondition(app.typing[id] == "루카" && app.room(id)!.messages[1].read == false)
        try await Task.sleep(for: .milliseconds(1300))
        let first = await mock.turns
        precondition(first.count == 1 && first[0].messages.count == 2)
        let messages = app.room(id)!.recentContent(32)
        precondition(messages.count == 3 && messages[0].read && messages[1].read && messages[2].author == people[1].id)
        precondition(app.typing[id] == nil && app.room(solo.id)!.messages.isEmpty)
        app.resume(id)
        app.resume(id)
        try await Task.sleep(for: .milliseconds(1200))
        let resumed = await mock.turns
        precondition(resumed.count == 2 && resumed.last!.continuing)
        precondition(!resumed[1].speakers.contains { $0.id == messages[2].author })
        precondition(app.room(id)!.messages.last?.author != messages[2].author)
        precondition(app.send("취소", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(620))
        app.stop(id)
        precondition(app.send("실패", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(700))
        precondition(app.failures[id] != nil && app.typing[id] == nil && app.room(id)!.messages.count == 7)
        let reload = AIChatStore(directory: directory, readKey: { nil })
        precondition(reload.profile(p.id)?.knowledge == "바다" && reload.room(id)?.messages.count == 7)
        precondition(!reload.send("키 없음", photo: nil, to: id) && reload.room(id)?.messages.count == 7)
        let photo = AITurn.file(messages[0].photo!, at: directory)
        precondition(FileManager.default.fileExists(atPath: photo.path))
        reload.removeRoom(id)
        reload.removeRoom(solo.id)
        try reload.removeProfile(p)
        precondition(FileManager.default.fileExists(atPath: avatar.path) && FileManager.default.fileExists(atPath: photo.path))
        for item in reload.trash.reversed() { try reload.purgeTrash(item.id) }
        precondition(!FileManager.default.fileExists(atPath: avatar.path) && !FileManager.default.fileExists(atPath: photo.path))
        print("PASS 연속 전송 / 읽음·작성 중 / 수동 이어가기 / 취소·실패 / 재실행·사진 삭제")
        try await membership()
        try await trashRecovery()
        try await romance()
        try storyActions()
        try groupStory()
        try await restoreRomance()
        try await storyFeatures()
        try await storyTimeHistoryAndAffinity()
        try await storyClock()
        try await storyDays()
        try storyCalendar()
        try await replyClockRecovery()
        try await contactRules()
        try await freeChat()
        try builtInManagement()
        try await longTermMemory()
        try importedMemories()
        async let recap: Void = storyRecap()
        async let ideas: Void = replyIdeas()
        _ = try await (recap, ideas)
    }

    private static func storyLife() throws {
        let p = AIProfile.examples()[0]
        var day = AIStoryLife(), night = AIStoryLife()
        night.routine = .night
        let noon = AIWorld(time: "2026년 12월 31일 오후 12:15", storyDay: 3)
        precondition(day.activity(at: noon).action == "식사 중" && night.sleeping(at: noon))
        day.workplace = "서점"
        precondition(day.activity(at: AIWorld(time: "오전 10시")).place == "서점")
        precondition(day.sleeping(at: AIWorld(time: "밤 11시")))
        precondition(day.activity(at: AIWorld()).action == "시간 미정")
        day.react(to: AIReply(profile: p, text: "널 믿어. 보고 싶었어. 그래도 조금 서운해. 질투나. 화났어."))
        precondition(day[.trust] == 53 && day[.attachment] == 33 && day[.hurt] == 6)
        precondition(day[.anger] == 7 && day[.jealousy] == 6)
        day[.anger] = 150
        day[.jealousy] = -1
        precondition(day[.anger] == 100 && day[.jealousy] == 0)
        let legacy = try JSONDecoder().decode(AIWorld.self, from: Data(#"{"time":"","actors":[],"place":"","bonds":[]}"#.utf8))
        precondition(legacy.life(p.id).together && legacy.plans == nil)

        func infer(_ line: String) -> AIStoryPlan? { AIStoryPlan.inferred(line, in: noon, owner: p.id, audience: [p.id]) }
        let plan = infer("내일 오후 세 시 반에 카페에서 만나자")!
        precondition(plan.day == 4 && plan.minutes == 930 && !plan.due(in: noon))
        precondition(!plan.due(in: AIWorld(time: "오후 3:29", storyDay: 4)))
        precondition(plan.due(in: AIWorld(time: "오후 3:30", storyDay: 4)))
        precondition(!plan.due(in: AIWorld(time: "오후 3:30", storyDay: 5)))
        precondition(infer("내일 보자?") == nil && infer("내일 만나기로 했는데 취소하자") == nil)
        precondition(infer("기억하지 마. 내일 보자") == nil && infer("(다음 날 아침) 보자") == nil)
        print("PASS 극중 시각별 일과 / 독립 감정과 범위 / 구버전 읽기 / 약속과 시간 이동 구분")

        var book = AIMemoryBook()
        let messages = (0..<32).map { i in
            AIMessage(name: "나", text: i == 31 ? "내가 좋아하는 차가 뭐였지?" : String(repeating: "가", count: 700),
                      read: i != 31, worldAfter: i < 16 ? AIWorld(storyDay: 2) : noon)
        }
        let room = AIRoom(members: [p.id], messages: messages, romance: AIRomance(), world: noon)
        func remember(_ kind: AIMemoryKind, _ line: String) {
            book.add(.init(kind: kind, text: line), owner: p.id, room: room, witnesses: [p.id], date: Date())
        }
        remember(.preference, "좋아하는 차는 얼그레이")
        remember(.event, "첫 만남은 전시회였다")
        remember(.relationship, "오래된 친구 사이")
        for i in 0...AIMemoryBook.capacity { remember(.event, "산책 \(i)") }
        var turn = AITurn(room: room, members: [p], user: "나", model: "mock", directory: .temporaryDirectory, continuing: false)
        turn.memory = book.context(for: turn, room: room, rooms: [room])
        let facts = turn.memory.recalls[p.id]!.facts.map(\.text)
        precondition(facts.count <= 4 && facts.joined().count <= 420)
        precondition(facts.contains("좋아하는 차는 얼그레이") && facts.contains("첫 만남은 전시회였다") && facts.contains("오래된 친구 사이"))
        precondition(turn.timeline.past.count <= 6 && turn.timeline.current.map(\.text).joined().count <= 4200)
        precondition(turn.timeline.current.last?.id == messages.last?.id && turn.messages.count == messages.count)
        var burst = room
        burst.messages = (0..<32).map { i in
            AIMessage(name: "나", text: String(repeating: "가", count: i == 31 ? 6000 : 1200), worldAfter: noon)
        }
        let rapid = AITurn(room: burst, members: [p], user: "나", model: "mock", directory: .temporaryDirectory, continuing: false)
        precondition(rapid.currentMessages.count == 1 && rapid.currentMessages.last?.text.count == 6000)
        precondition(rapid.timeline.past.isEmpty && burst.messages.count == 32)
        print("PASS 중요도 기반 보관 / 회상·지난 장면·현재 대화 전송량 제한 / 원문 보존")
    }

    @MainActor
    private static func presence() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let mock = MockChat()
        let app = AIChatStore(directory: path, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let a = app.profiles[0], b = app.profiles[1]
        let room = AIRoom(members: [a.id, b.id], romance: AIRomance(), world: AIWorld(time: "오후 1시", storyDay: 1))
        try app.storeRoom(room)
        let id = room.id
        precondition(app.send("(루카가 자리를 떠난다) 내 취미는 종이접기야", photo: nil, to: id))
        try await settle(app, id)
        let one = app.room(id)!
        precondition(one.audience == [a.id] && one.lastContent?.author == a.id && one.lastContent?.witnesses == [a.id])
        precondition(app.memory.items.count == 1 && app.memory.items.first?.witnesses == [a.id])
        precondition(app.makeTurn(one, forced: b.id).speakers.isEmpty)
        precondition(app.send("(혼자 집에 도착한다) 혼자 쓴 비밀", photo: Data([0, 1, 2]), to: id))
        try await settle(app, id)
        let alone = app.room(id)!
        precondition(alone.audience.isEmpty && !app.canResume(alone) && !app.canSuggest(alone))
        precondition(alone.state.place == "집" && alone.lastContent?.witnesses == [] && !alone.lastContent!.read)
        app.resume(id)
        let firstCalls = await mock.turns
        precondition(firstCalls.count == 1 && firstCalls[0].members.map(\.id) == [a.id])
        precondition(app.send("(다시 만난다) 안녕", photo: nil, to: id))
        try await settle(app, id)
        let calls = await mock.turns
        precondition(calls.count == 2 && calls[1].speakers.count == 2)
        let prompt = try body(AIGemini.makeRequest(calls[1], key: "mock"))
        let ideas = try AIAssist.replies(calls[1], avoiding: []).content()
        for line in [prompt, ideas] {
            precondition(!line.contains("종이접기") && !line.contains("혼자 쓴 비밀") && !line.contains("inlineData"))
        }
        let rejoined = app.room(id)!
        precondition(rejoined.messages.first { $0.id == alone.lastContent?.id }?.read == false)
        app.nextScene(id, description: "다음 날")
        let source = app.room(id)!.recapSource(memory: app.memory, mode: .romance, user: "나", model: "mock")!
        let recap = try AIAssist.recap(source).content()
        precondition(!recap.contains("종이접기") && !recap.contains("혼자 쓴 비밀"))
        print("PASS 이탈·재합류 / 현장 외 발화 및 호출 차단 / 사진·기억·추천·요약·읽음 분리")
    }

    @MainActor
    private static func appointments() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let mock = MockChat()
        let app = AIChatStore(directory: path, readKey: { "mock" }) { turn, _ in
            _ = try await mock.reply(turn)
            let text = turn.alternativeTo == nil ? "보고 싶었어." : "조금 서운해."
            return AIResponse(replies: [AIReply(profile: turn.speakers[0], text: text)])
        } assistant: { try await offline($0, $1) }
        let p = app.profiles[0]
        let room = AIRoom(members: [p.id], romance: AIRomance(), world: AIWorld(time: "오전 10시", storyDay: 1))
        try app.storeRoom(room)
        let id = room.id
        func say(_ line: String) async throws {
            precondition(app.send(line, photo: nil, to: id))
            try await settle(app, id)
        }
        try await say("내일 오후 3시에 카페에서 만나자")
        let before = app.room(id)!.state
        precondition(before.day == 1 && before.schedule.count == 1 && !before.schedule[0].prompted)
        let save = try app.savePoint(in: id, name: "약속 전")
        try await say("(다음 날 오후 2시) 안녕")
        try await say("(한 시간 뒤) 뭐 해?")
        let current = app.room(id)!.state
        precondition(current.day == 2 && current.schedule[0].prompted && current.life(p.id)[.attachment] == 39)
        app.reroll(id)
        try await settle(app, id)
        let alternate = app.room(id)!.state
        precondition(alternate.schedule == current.schedule && alternate.life(p.id)[.attachment] == 36 && alternate.life(p.id)[.hurt] == 6)
        try app.selectAnswer(0, in: id)
        precondition(app.room(id)!.state == current)
        try await say("그래")
        let turns = await mock.turns
        precondition(turns.count == 5)
        let flags = try turns.map { try body(AIGemini.makeRequest($0, key: "mock")).contains("오늘 먼저 꺼낼 약속") }
        precondition(flags == [false, false, true, true, false])
        let branch = try app.loadPoint(save, from: id)
        let loaded = AIChatStore(directory: path, readKey: { nil })
        precondition(loaded.room(branch)?.state == before && loaded.room(id)?.state.schedule[0].prompted == true)
        let history = loaded.room(id)!.history(profiles: loaded.profiles, memories: loaded.memory.items)
        precondition(history.contains { $0.changes.contains { $0.label.hasSuffix("애착") } })
        print("PASS 약속 시각부터 1회 반영 / 추가 호출 없음 / 다시 뽑기·이전 답변 선택·분기·재실행·감정 이력")
    }

    @MainActor
    private static func scheduledContact() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let mock = MockChat()
        let app = AIChatStore(directory: path, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let p = app.profiles[0]
        var world = AIWorld(time: "밤 11시", storyDay: 1)
        world.addPlan(AIStoryPlan(owner: p.id, day: 2, minutes: 540, title: "아침 산책", audience: [p.id]))
        let room = AIRoom(members: [p.id], messages: [AIMessage(name: "나", text: "안녕", read: true),
                   AIMessage(author: p.id, name: p.name, text: "잘 자", worldAfter: world)],
                   romance: AIRomance(), world: world, contact: .quick)
        try app.storeRoom(room)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400 + 12 * 3600)
        precondition(app.checkContact(now: now) == nil)
        world.advanceMinutes(600)
        var life = world.life(p.id)
        life.together = false
        world.setLife(life, for: p.id)
        try app.editWorld(world, roomID: room.id)
        precondition(app.checkContact(now: now) == nil)
        life.together = true
        world.setLife(life, for: p.id)
        try app.editWorld(world, roomID: room.id)
        precondition(app.checkContact(now: now) == room.id)
        try await settle(app, room.id)
        let calls = await mock.turns
        precondition(calls.count == 1 && calls[0].proactive && calls[0].world.reminder(for: calls[0])?.title == "아침 산책")
        precondition(app.room(room.id)?.state.day == 2 && app.room(room.id)?.state.schedule.first?.prompted == true)
        precondition(app.checkContact(now: now.addingTimeInterval(600)) == nil)
        print("PASS 수면·부재 시 선톡 차단 / 약속을 기존 선톡에 반영 / 추가 호출 방지")
    }

    @MainActor
    private static func membership() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let store = AIChatStore(directory: base, readKey: { "test" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let a = store.profiles[0], b = store.profiles[1], c = store.profiles[2]
        let id = try store.freeChat(with: a.id, romance: false)
        var draft = store.room(id)!
        precondition(draft.messages.isEmpty)
        draft.members += [b.id, c.id]
        try store.storeRoom(draft)
        draft.search.toggle()
        draft.members.swapAt(1, 2)
        try store.storeRoom(draft)
        let invited = store.room(id)!
        precondition(invited.messages.map(\.text) == ["루카님이 초대되었습니다.", "소이님이 초대되었습니다."])
        precondition(invited.messages.allSatisfy { $0.membership == .invited && !$0.mine && !$0.read })
        precondition(invited.lastContent == nil && store.canResume(invited) && store.makeTurn(invited).messages.isEmpty)
        let new = AIRoom(members: [a.id, b.id])
        try store.storeRoom(new)
        precondition(store.room(new.id)!.messages.map(\.membership) == [.invited, .invited])
        precondition(store.send("@luka 요즘 무슨 음악 들어?", photo: nil, to: id))
        draft.members.removeAll { $0 == c.id }
        try store.storeRoom(draft)
        let left = store.room(id)!
        precondition(left.messages.last?.text == "소이님이 나갔습니다." && left.messages.last?.membership == .left)
        precondition(left.lastContent?.read == false && store.canResume(left) && store.typing[id] == nil)
        let turn = store.makeTurn(left)
        precondition(!turn.continuing && turn.messages.count == 1 && turn.speakers.map(\.id) == [b.id])
        let request = try AIGemini.makeRequest(turn, key: "mock")
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(!body.contains("초대되었습니다") && !body.contains("나갔습니다"))
        store.resume(id)
        try await Task.sleep(for: .milliseconds(1250))
        let calls = await mock.turns
        let after = store.room(id)!
        precondition(calls.count == 1 && after.messages[2].read && !after.messages[3].read && after.lastContent?.author == b.id)
        draft.members = [b.id]
        try store.storeRoom(draft)
        let direct = store.room(id)!
        precondition(direct.messages.last?.text == "하루님이 나갔습니다." && !store.canResume(direct))
        precondition(store.makeTurn(direct).speakers.isEmpty && store.memory.items.isEmpty)
        let custom = AIProfile(name: "봄", handle: "spring")
        try store.storeProfile(custom, photo: nil)
        draft.members.append(custom.id)
        try store.storeRoom(draft)
        try store.removeProfile(custom)
        let restored = AIChatStore(directory: base, readKey: { nil }).room(id)!
        precondition(restored.messages.suffix(2).map(\.text) == ["봄님이 초대되었습니다.", "봄님이 나갔습니다."])
        precondition(restored.recentContent(32).count == 2 && restored.wasGroup == true)
        print("PASS 초대·퇴장 안내 / 복수 초대·재저장 / 응답 취소와 읽음 / 자문자답 방지 / 프로필 삭제·재실행")
    }

    @MainActor
    private static func romance() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let story = AIRomanceStory.all[0]
        precondition(Set(AIRomanceStory.all.map(\.id)).count == 6 && AIRomanceStory.all.allSatisfy {
            $0.age >= 20 && $0.choices.count == 2 && !$0.persona.isEmpty
        })
        let legacy = AIProfile(name: "내 계정", handle: story.id)
        let oldRoom = AIRoom(members: [legacy.id], messages: [AIMessage(name: "나", text: "기존 기록")])
        let old = AIArchive(profiles: [legacy], rooms: [oldRoom])
        let bytes = try JSONEncoder().encode(old)
        precondition(!String(decoding: bytes, as: UTF8.self).contains("romance"))
        try bytes.write(to: base.appending(path: "conversations.json"))
        let app = AIChatStore(directory: base, readKey: { "test" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        precondition(app.room(oldRoom.id)?.romance == nil && app.room(oldRoom.id)?.messages.first?.text == "기존 기록")
        var settings = story.settings
        settings.role = "여행 작가"
        settings.boundaries = "질투 표현 제외"
        settings.level = .adult
        let id = try app.beginStory(story, settings: settings)
        let newRoom = app.room(id)!
        precondition(!newRoom.search && newRoom.messages.count == 1 && newRoom.messages[0].chapter == .opening)
        var character = app.members(newRoom)[0]
        precondition(character.handle != legacy.handle && character.id != legacy.id)
        character.name = "편집한 이름"
        try app.storeProfile(character, photo: nil)
        let second = try app.beginStory(story, settings: story.settings)
        precondition(second != id && app.room(second)?.members == [character.id] && app.archive.profiles.count == 2)
        precondition(app.profile(character.id)?.name == "편집한 이름" && app.room(second)?.romance?.level == .flirt)
        func turn(_ room: AIRoom) -> AITurn {
            AITurn(room: room, members: app.members(room), user: "me", model: "gemini-3.8-flash", directory: base, continuing: false)
        }
        func prompt(_ room: AIRoom) throws -> String {
            let request = try AIGemini.makeRequest(turn(room), key: "mock")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let instruction = body["systemInstruction"] as! [String: [[String: String]]]
            return instruction["parts"]![0]["text"]!
        }
        var edited = newRoom
        for level in AIRomanceLevel.allCases {
            edited.romance?.level = level
            edited.romance?.style = .chat
            try app.storeRoom(edited)
            let text = try prompt(app.room(id)!)
            precondition(text.contains(level.detail) && text.contains(settings.role) && text.contains(settings.boundaries))
            precondition(text.contains("메신저처럼") && text.contains(story.scene))
        }
        let ordinary = try prompt(oldRoom)
        precondition(!ordinary.contains("친밀도 상한") && !ordinary.contains(story.scene))
        let rejected = Data(#"{"candidates":[{"finishReason":"SAFETY"}]}"#.utf8)
        do { _ = try AIGemini.parse(rejected, status: 200, turn: turn(edited)); fatalError() }
        catch AIChatFailure.rejected {}
        let refused = Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8)
        do { _ = try AIGemini.parse(refused, status: 200, turn: turn(edited)); fatalError() }
        catch AIChatFailure.rejected {}
        precondition(app.send("거부", photo: Data([8]), to: id))
        try await Task.sleep(for: .milliseconds(850))
        let cut = app.room(id)!
        precondition(cut.messages.last?.chapter == .unavailable && cut.messages.count == 3)
        precondition(!cut.messages[1].read && app.typing[id] == nil && app.failures[id] == nil)
        let calls = await mock.turns
        precondition(calls.count == 1 && turn(cut).messages.count == 1)
        precondition(app.send("평범한 안부", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(1100))
        let newTurns = await mock.turns
        precondition(newTurns.count == 2 && newTurns[1].messages.compactMap(\.photo).isEmpty)
        precondition(!newTurns[1].messages.contains { $0.text == "거부" })
        precondition(app.room(id)!.messages.count == 5 && app.room(id)!.messages.last?.text == "좋아!")
        let after = try prompt(app.room(id)!)
        precondition(!after.contains(story.scene) && after.contains(settings.relationship))
        app.nextScene(id, description: "다음 날")
        let restored = AIChatStore(directory: base, readKey: { nil })
        precondition(restored.room(id)?.romance == edited.romance && restored.room(id)?.messages.last?.chapter == .transition)
        precondition(restored.room(oldRoom.id)?.messages[0].text == "기존 기록")
        print("PASS 이전 버전 보존 / 캐릭터와 계정 충돌 / 방별 수위 5단계 / 거절·장면 분리 / 사진 재전송 방지")
    }

    @MainActor
    private static func storyActions() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let people = AIProfile.examples()
        let haru = people[0]
        let old = AIRoom(members: [haru.id], messages: [AIMessage(name: "나", text: "기존 대화")],
                         romance: AIRomance(style: .chat, relationship: "친구"))
        let legacy = AIArchive(profiles: people, rooms: [old], memory: AIMemoryBook(), storyStyleVersion: nil)
        try JSONEncoder().encode(legacy).write(to: directory.appending(path: "conversations.json"))
        let store = AIChatStore(directory: directory, readKey: { nil })
        var dm = store.room(old.id)!
        precondition(dm.usesActions && dm.messages.first?.text == "기존 대화" && dm.romance?.relationship == "친구")
        for story in AIRomanceStory.all {
            let id = try store.beginStory(story, settings: story.settings)
            precondition(store.room(id)!.messages.first!.text == "(\(story.action))\n\(story.opening)")
            precondition(story.openingText(.chat) == story.opening)
        }
        func required(_ turn: AITurn) throws -> [String] {
            let request = try AIGemini.makeRequest(turn, key: "mock")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let config = json["generationConfig"] as! [String: Any]
            let schema = config["responseJsonSchema"] as? [String: Any]
            let item = schema?["items"] as? [String: Any]
            return item?["required"] as? [String] ?? []
        }
        dm.messages = [AIMessage(name: "나", text: "(창가에 앉는다) 무슨 곡이야?", memoryOwners: [haru.id])]
        let sample = #"[{"speaker":"haru","action":"(이어폰 한쪽을 내민다.)","text":"같이 들을래?","kind":"event","memory":"사용자와 음악을 들었다."}]"#
        for enabled in [false, true] {
            dm.memoryEnabled = enabled
            let turn = store.makeTurn(dm)
            let fields = try required(turn)
            precondition(turn.usesActions && fields.contains("action") && turn.memory.collecting == enabled)
            let reply = try AIGemini.parse(payload(sample), status: 200, turn: turn)
            precondition(reply.replies.count == 1 && reply.replies[0].text == "(이어폰 한쪽을 내민다.)\n같이 들을래?")
            precondition((reply.replies[0].note != nil) == enabled)
        }
        var group = dm
        group.members.append(people[1].id)
        group.romance?.style = .chat
        group.messages = [AIMessage(name: "나", text: "안녕!")]
        let multi = store.makeTurn(group)
        let fields = try required(multi)
        let response = try AIGemini.parse(payload(sample), status: 200, turn: multi)
        precondition(multi.isGroup && !fields.contains("action") && response.replies[0].text == "같이 들을래?")
        group.messages.append(AIMessage(author: people[1].id, name: "루카", text: "다들 뭐 해?"))
        let next = store.makeTurn(group)
        precondition(next.speakers.count == 1 && next.isGroup && !next.usesActions)
        let nextRequest = try AIGemini.makeRequest(next, key: "mock")
        precondition(String(decoding: nextRequest.httpBody!, as: UTF8.self).contains("각자 다른 장소에서 온라인"))
        try store.setEnabled(false, keys: [people[1].builtInKey!])
        let partial = store.makeTurn(group)
        precondition(partial.members.count == 1 && partial.isGroup && !partial.usesActions)
        dm.romance?.style = .chat
        try store.storeRoom(dm)
        let restored = AIChatStore(directory: directory, readKey: { nil })
        precondition(restored.room(dm.id)?.romance?.style == .chat)
        print("PASS 기존 개인 스토리 전환 / 행동과 대사 한 메시지 / 메모 동시 수집 / 온라인 단체방·이어가기 / 문체 저장")
    }

    @MainActor
    private static func groupStory() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let people = AIProfile.examples()
        let a = people[0], b = people[1], c = people[2]
        let oldGroup = AIRoom(members: [a.id, b.id], romance: AIRomance(style: .scene, relationship: "친구"))
        let last = AIMessage(author: a.id, name: a.name, text: "(악보를 펼친다.)\n여기부터 해볼까?")
        var personal = AIRoom(members: [a.id], messages: [last], romance: AIRomance(scene: "공연 직전의 연습실"))
        let legacy = AIArchive(profiles: people, rooms: [oldGroup, personal], memory: AIMemoryBook(), storyStyleVersion: 1)
        try JSONEncoder().encode(legacy).write(to: base.appending(path: "conversations.json"))
        let store = AIChatStore(directory: base, readKey: { nil })
        var old = store.room(oldGroup.id)!
        precondition(old.romance?.style == .chat && old.romance?.relationship == "친구")
        precondition(store.room(personal.id)!.usesActions)
        old.romance?.style = .scene
        try store.storeRoom(old)
        personal.members.append(b.id)
        try store.storeRoom(personal)
        let invited = store.room(personal.id)!
        let next = store.makeTurn(invited)
        precondition(next.isGroup && next.usesActions && next.continuing && !next.afterCut)
        precondition(next.speakers.map(\.id) == [b.id] && next.joinedAfter[last.id] == ["@luka"])
        let request = try AIGemini.makeRequest(next, key: "mock")
        let raw = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(raw.contains("단체 스토리") && raw.contains("공연 직전의 연습실") && raw.contains("악보를 펼친다"))
        precondition(!raw.contains("각자 다른 장소에서 온라인") && !raw.contains("개인 스토리") && !raw.contains("초대되었습니다"))
        precondition(!raw.contains(b.id.uuidString) && raw.contains(AIRomanceLevel.flirt.detail))
        var scene = invited
        scene.members.append(c.id)
        scene.limit = 2
        scene.messages.append(AIMessage(name: "나", text: "후렴부터 맞춰 볼까?", memoryOwners: Set(scene.members)))
        let turn = store.makeTurn(scene)
        let json = try JSONSerialization.jsonObject(with: AIGemini.makeRequest(turn, key: "mock").httpBody!) as! [String: Any]
        let config = json["generationConfig"] as! [String: Any]
        let schema = config["responseJsonSchema"] as! [String: Any]
        let item = schema["items"] as! [String: Any]
        precondition((item["required"] as! [String]).contains("action") && schema["maxItems"] as? Int == 2)
        precondition(turn.memory.collecting)
        let lines = """
        [{"speaker":"haru","action":"펜을 루카 쪽으로 건넨다.","text":"시작점 표시해 줘."},
         {"speaker":"haru","action":"반복","text":"중복"},
         {"speaker":"luka","action":"펜을 받아 악보에 동그라미를 친다.","text":"여기지?"},
         {"speaker":"soi","action":"늦은 반응","text":"다음에"}]
        """
        let result = try AIGemini.parse(payload(lines), status: 200, turn: turn)
        precondition(result.replies.map(\.profile.id) == [a.id, b.id])
        precondition(result.replies.map(\.text) == ["(펜을 루카 쪽으로 건넨다.)\n시작점 표시해 줘.", "(펜을 받아 악보에 동그라미를 친다.)\n여기지?"])
        scene.messages.append(AIMessage(name: "나", text: "@luka 준비됐어?"))
        let called = store.makeTurn(scene)
        precondition(called.speakers.map(\.id) == [b.id] && called.usesActions && called.structuredReply)
        let restored = AIChatStore(directory: base, readKey: { nil })
        precondition(restored.room(oldGroup.id)!.usesActions && restored.room(personal.id)!.usesActions)
        restored.nextScene(personal.id, description: "공연 다음 날")
        let cut = restored.makeTurn(restored.room(personal.id)!)
        precondition(cut.afterCut && cut.usesActions && cut.joinedAfter.isEmpty && cut.messages.count == 1)
        var alone = restored.room(personal.id)!
        alone.members = [a.id]
        try restored.storeRoom(alone)
        let single = restored.room(personal.id)!
        precondition(!single.isGroup && single.usesActions)
        print("PASS 개인에서 단체 스토리 전환 / 합류 시점 / 행동 교대·호명·인원 제한 / 장면 전환 / 기존 온라인 방 보존")
    }

    @MainActor
    private static func restoreRomance() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let store = AIChatStore(directory: base, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let first = store.profiles[0], second = store.profiles[1]
        let extra = try store.addCharacter(AICharacter.all.first { $0.id == "kana" }!)
        let options = AIRomance(level: .kiss, relationship: "오래된 연인", scene: "비 오는 역", role: "여행자")
        let photo = UUID(), file = AITurn.file(photo, at: base)
        try Data([1,2,3]).write(to: file)
        var draft = AIRoom(title: "원래 이야기", members: [first.id], search: false, limit: 2,
                           messages: [AIMessage(name: "나", text: "둘이 보던 사진", photo: photo, read: true)], romance: options)
        let id = draft.id
        try store.storeRoom(draft)
        precondition(store.send("나는 장미차를 좋아해", photo: nil, to: id))
        try await settle(store, id)
        let origin = store.room(id)!
        precondition(origin.messages.count == 3 && store.memory.items.count == 1)
        draft.members.append(extra.id)
        draft.title = "단체 연습"
        draft.romance?.relationship = "동료"
        draft.search = true
        try store.storeRoom(draft)
        let group = store.room(id)!
        let point = group.returnPoints!.first!
        precondition(point.count == 3 && store.playMode(group) == .roleplay && group.romance?.level == .glance)
        precondition(group.lastContent?.chapter == .transition && store.memory.items[0].retired)
        precondition(store.send("보라색 모자를 좋아해", photo: nil, to: id))
        try await settle(store, id)
        let current = store.room(id)!
        precondition(store.memory.items.count == 3 && current.messages.count == 7)
        let reload = AIChatStore(directory: base, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        precondition(reload.send("취소", photo: nil, to: id))
        try reload.restoreStory(id, before: point.id)
        let restored = reload.room(id)!
        let copy = reload.rooms.first { $0.excludedMemoryRooms?.contains(id) == true }!
        precondition(reload.typing[id] == nil && restored.members == [first.id] && reload.playMode(restored) == .romance)
        precondition(restored.title == origin.title && restored.romance == options && !restored.search && restored.limit == 2)
        precondition(restored.messages.map(\.id) == origin.messages.map(\.id) && !reload.canResume(restored))
        precondition(copy.title.contains("초대 후") && copy.members == group.members && copy.messages.count == 8)
        precondition(reload.playMode(copy) == .roleplay && reload.makeTurn(copy).messages.first?.chapter == .transition)
        precondition(reload.memory.items.filter { $0.roomID == id && !$0.retired }.count == 1)
        precondition(reload.memory.items.filter { $0.roomID == copy.id }.count == 2)
        var next = restored
        next.messages.append(AIMessage(name: "나", text: "계속해 볼까?"))
        let turn = reload.makeTurn(next)
        let request = try AIGemini.makeRequest(turn, key: "mock")
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        precondition(!turn.afterCut && !turn.isGroup && body.contains("장미차") && body.contains("비 오는 역"))
        precondition(!body.contains("보라색") && !body.contains(extra.name) && body.contains("inlineData"))
        precondition(turn.memory.recalls[first.id]?.facts.count == 1)
        do { try reload.restoreStory(id, before: point.id); fatalError() } catch is AIChatStore.ValidationError {}
        let persisted = AIChatStore(directory: base, readKey: { nil })
        precondition(persisted.room(id)?.romance == options && persisted.room(copy.id)?.messages.count == 8)
        persisted.removeRoom(copy.id)
        precondition(FileManager.default.fileExists(atPath: file.path))
        persisted.removeRoom(id)
        precondition(FileManager.default.fileExists(atPath: file.path))
        try persisted.purgeTrash(persisted.trash[0].id)
        precondition(FileManager.default.fileExists(atPath: file.path))
        try persisted.purgeTrash(persisted.trash[0].id)
        precondition(!FileManager.default.fileExists(atPath: file.path))

        var legacy = current
        legacy.returnPoints = nil
        let data = AIArchive(profiles: store.profiles, rooms: [legacy], memory: store.memory)
        try JSONEncoder().encode(data).write(to: base.appending(path: "conversations.json"))
        let older = AIChatStore(directory: base, readKey: { nil })
        let inferred = older.room(id)!.returnPoints!.first!
        precondition(inferred.activeMemories == nil && inferred.members == [first.id] && inferred.count == origin.messages.count)
        try older.restoreStory(id, before: inferred.id)
        precondition(older.playMode(older.room(id)!) == .romance && !older.makeTurn(older.room(id)!).afterCut)

        var chain = AIRoom(members: [first.id], messages: [AIMessage(name: "나", text: "두 사람의 대화")], romance: options)
        try older.storeRoom(chain)
        chain.members.append(second.id)
        try older.storeRoom(chain)
        chain.members.append(extra.id)
        try older.storeRoom(chain)
        let steps = older.room(chain.id)!.returnPoints!
        precondition(steps.count == 2)
        try older.restoreStory(chain.id, before: steps[1].id)
        precondition(older.room(chain.id)!.members == [first.id, second.id] && older.room(chain.id)!.returnPoints?.count == 1)
        try older.restoreStory(chain.id, before: steps[0].id)
        precondition(older.room(chain.id)!.members == [first.id] && older.room(chain.id)!.messages.count == 1)
        print("PASS 초대 전 로맨스 복원 / 설정·기억·사진 보존 / 초대 후 대화 분리 / 재실행·구버전·복수 초대")
    }

    @MainActor
    private static func storyFeatures() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = AIChatStore(directory: folder, readKey: { "fake" }) { turn, _ in
            let new = turn.alternativeTo != nil
            let lines = new
                ? #"[{"speaker":"haru","text":"강으로 갈래?","action":"지도를 접는다.","state":{"place":"강변","items":"지도","target":"luka","feeling":"경쟁","reason":"먼저 도착하겠다고 했다.","delta":-20},"kind":"event","memory":"하루가 강에 가자고 함"}]"#
                : #"[{"speaker":"haru","text":"기차 탈까?","action":"표를 꺼낸다.","state":{"time":"저녁","place":"기차역","clothing":"회색 코트","items":"승차권","pose":"플랫폼에 서 있다","target":"luka","feeling":"신뢰","reason":"루카가 길을 찾았다.","delta":8},"kind":"event","memory":"하루가 기차를 타자고 함"}]"#
            return try AIGemini.parse(payload(lines), status: 200, turn: turn)
        } assistant: { try await offline($0, $1) }
        var a = app.profiles[0]
        let b = app.profiles[1]
        a.replyLength = .long
        a.initiative = .active
        try app.storeProfile(a, photo: nil)
        let r = AIRoom(members: [a.id,b.id], search: false, romance: AIRomance())
        try app.storeRoom(r)
        let id = r.id
        precondition(app.send("(저녁)\n@haru 다음에 어디로 갈까?", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(1480))
        let first = app.room(id)!
        precondition(first.state.place == "기차역" && first.state.actors[a.id]?.items == "승차권")
        precondition(first.state.bond(from: a.id, to: b.id).affinity == 55 && first.state.bond(from: b.id, to: a.id).affinity == 50)
        let web = try AIGemini.makeRequest(app.makeTurn(first), key: "fake")
        let raw = String(decoding: web.httpBody!, as: UTF8.self)
        precondition(raw.contains("기차역") && raw.contains("회색 코트") && raw.contains("루카가 길을 찾았다") && !raw.contains(a.id.uuidString))
        let style = app.makeTurn(AIRoom(members: [a.id]))
        let detail = String(decoding: try AIGemini.makeRequest(style, key: "fake").httpBody!, as: UTF8.self)
        precondition(detail.contains(AIReplyLength.long.prompt) && detail.contains(AIInitiative.active.prompt))
        precondition(app.memory.items.count == 2)
        let point = try app.savePoint(in: id, name: "기차")
        app.reroll(id)
        try await Task.sleep(for: .milliseconds(800))
        let rolled = app.room(id)!
        let rolledLog = rolled.history(profiles: app.profiles, memories: app.memory.items)
        precondition(rolledLog.count == 2 && rolledLog[0].place == "강변" && rolledLog[1].time == "저녁")
        precondition(rolledLog[0].changes.contains { $0.delta == -5 && $0.after == "경쟁 45" })
        precondition(rolled.choices?.versions.count == 2 && rolled.messages.count == first.messages.count)
        precondition(rolled.state.place == "강변" && rolled.state.actors[a.id]?.items == "지도")
        precondition(rolled.state.bond(from: a.id, to: b.id).affinity == 45)
        let active = app.memory.items.filter { !$0.retired }
        precondition(active.count == 2 && active.allSatisfy { $0.text.contains("강") })
        let loaded = try app.loadPoint(point, from: id)
        let branch = app.room(loaded)!
        let originalLog = branch.history(profiles: app.profiles, memories: app.memory.items)
        precondition(originalLog.count == 2 && originalLog[0].time == "저녁" && originalLog[0].place == "기차역")
        precondition(originalLog[0].changes.contains { $0.delta == 5 && $0.after == "신뢰 55" })
        precondition(branch.state == first.state && branch.lastContent?.text == first.lastContent?.text)
        precondition(branch.contact == .off && branch.saves == nil && branch.choices == nil)
        let branchTurn = app.makeTurn(branch)
        precondition(branchTurn.memory.recalls[b.id]?.facts.contains { $0.text.contains("기차") } == true)
        precondition(branchTurn.memory.recalls[b.id]?.facts.contains { $0.text.contains("강") } != true)
        app.reroll(loaded)
        try await Task.sleep(for: .milliseconds(800))
        let branchRoll = app.makeTurn(app.room(loaded)!)
        precondition(branchRoll.world == rolled.state)
        precondition(branchRoll.memory.recalls[b.id]?.facts.contains { $0.text.contains("기차") } != true)
        precondition(branchRoll.memory.recalls[b.id]?.facts.contains { $0.text.contains("강") } == true)
        try app.selectAnswer(0, in: loaded)
        precondition(app.room(loaded)?.state == first.state && app.room(id)?.state == rolled.state)
        try app.selectAnswer(0, in: id)
        precondition(app.room(id)?.state == first.state && app.memory.items.count == 2)
        try app.selectAnswer(1, in: id)
        app.reroll(id)
        app.stop(id)
        precondition(app.room(id)?.choices?.selected == 1 && app.room(id)?.state == rolled.state)
        let reloaded = AIChatStore(directory: folder, readKey: { nil })
        precondition(reloaded.room(id)?.choices?.selected == 1 && reloaded.room(loaded)?.state == first.state)
        let earlier = try reloaded.savePoint(in: id, name: "내 질문", through: first.messages.first(where: { $0.mine })!.id)
        let fromQuestion = try reloaded.loadPoint(earlier, from: id)
        precondition(reloaded.room(fromQuestion)?.lastContent?.read == false && reloaded.room(fromQuestion)?.state.place == "")
        try reloaded.removePoint(point, from: id)
        precondition(reloaded.room(id)?.saves?.count == 1 && reloaded.room(loaded) != nil)
        let savedTurn = reloaded.makeTurn(reloaded.room(loaded)!)
        precondition(savedTurn.memory.recalls[b.id]?.facts.contains { $0.text.contains("기차") } == true)
        reloaded.nextScene(id, description: "다음 날")
        precondition(reloaded.room(id)!.state.place.isEmpty && reloaded.room(id)!.state.bonds.count == 1)
        print("PASS 장면 자동 갱신 / 방향별 관계 / 길이·적극성 / 리롤·후보 전환 / 저장 분기와 기억 격리")
    }

    @MainActor
    private static func storyTimeHistoryAndAffinity() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let app = AIChatStore(directory: path, readKey: { "fake" }) { turn, _ in
            let alternate = turn.alternativeTo != nil
            let note = AIMemoryNote(kind: .relationship, text: alternate ? "점점 조심스러워진다" : "진심을 털어놓아 믿음이 생겼다", affinity: alternate ? -1 : 3)
            return AIResponse(replies: [AIReply(profile: turn.speakers[0], text: alternate ? "생각할 시간을 줘." : "마음이 놓여.", note: note,
                                                change: AIWorldChange(place: "부둣가"))])
        } assistant: { try await offline($0, $1) }
        let a = app.profiles[0], b = app.profiles[1]
        let id = try app.freeChat(with: a.id, romance: true)
        func request(_ turn: AITurn) throws -> String {
            String(decoding: try AIGemini.makeRequest(turn, key: "fake").httpBody!, as: UTF8.self)
        }
        func score(_ app: AIChatStore, _ id: UUID) -> Int {
            app.memory.affinity(for: a.id, in: app.room(id)!, rooms: app.archive.rooms)
        }
        var scene = AIWorld(time: "전날 밤", place: "항구")
        try app.editWorld(scene, roomID: id)
        precondition(app.send("사실은 그때 정말 걱정했어", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(1210))
        let after = app.room(id)!
        let turn = app.makeTurn(after, forced: a.id)
        let story = try request(turn)
        precondition(story.contains("전날 밤") && story.contains("극중 시간") && !story.contains("현재 시각은"))
        precondition(!story.contains(app.memory.items.first!.date.ISO8601Format()))
        precondition(turn.memory.recalls[a.id]?.facts.first?.date == nil)
        let online = try request(app.makeTurn(AIRoom(members: [a.id,b.id], romance: AIRomance(style: .chat))))
        precondition(online.contains("현재 시각은") && !online.contains("독립된 극중 시간"))
        var proactive = turn
        proactive.proactive = true
        let initiative = try request(proactive)
        precondition(!initiative.contains("시간이 흘렀어") && initiative.contains("같은 순간"))
        scene = after.state
        let proposed = try JSONDecoder().decode(AIWorldChange.self, from: Data(#"{"time":"저녁"}"#.utf8))
        scene.apply(proposed, by: a.id, turn: proactive)
        precondition(scene.time == "전날 밤" && score(app, id) == 53)
        let save = try app.savePoint(in: id, name: "부두")
        app.reroll(id)
        try await Task.sleep(for: .milliseconds(760))
        precondition(score(app, id) == 49)
        let branch = try app.loadPoint(save, from: id)
        precondition(score(app, branch) == 53)
        precondition(app.memory.affinity(for: a.id, rooms: app.archive.rooms) == 49)
        app.nextScene(branch, description: "사흘 뒤")
        precondition(score(app, branch) == 53)
        try app.selectAnswer(0, in: id)
        let savedMessage = app.room(id)!.messages.last!.id
        scene.place = "역 앞"
        try app.editWorld(scene, roomID: id)
        scene.time = "해 뜰 무렵"
        try app.editWorld(scene, roomID: id)
        try app.editWorld(scene, roomID: id)
        var changed = app.room(id)!
        changed.romance?.relationship = "믿고 의지하는 사이"
        try app.storeRoom(changed)
        let log = app.room(id)!.history(profiles: app.profiles, memories: app.memory.items)
        precondition(log.count == 5 && log.first?.messageID == savedMessage)
        precondition(log.compactMap { $0.filtered(by: .relationship, query: "") }.count == 2)
        precondition(log.contains { $0.filtered(by: .scene, query: "역 앞") != nil })
        let earlier = try app.savePoint(in: id, name: "첫 대사", through: after.messages[0].id)
        let pre = try app.loadPoint(earlier, from: id)
        precondition(score(app, pre) == 50 && app.room(pre)?.state.time == "전날 밤")
        precondition(app.room(pre)?.historyEdits?.count == 1 && app.room(pre)?.romance?.relationship == "")
        app.nextScene(id, description: "며칠 뒤")
        let restart = AIChatStore(directory: path, readKey: { nil })
        let current = restart.room(id)!
        precondition(score(restart,id) == 53 && score(restart, branch) == 53)
        let next = restart.makeTurn(current)
        precondition(next.memory.recalls[a.id]?.affinity == 53 && next.memory.recalls[a.id]?.facts.isEmpty == true)
        let body = try request(next)
        precondition(!body.contains("진심을 털어") && !body.contains("부둣가"))
        precondition(current.history(profiles: restart.profiles, memories: restart.memory.items).count == 6)
        var invited = current
        invited.members.append(b.id)
        try restart.storeRoom(invited)
        let invitation = restart.room(id)!.returnPoints!.last!
        precondition(score(restart,id) == 53)
        try restart.editWorld(AIWorld(time: "다음 날"), roomID: id)
        try restart.restoreStory(id, before: invitation.id)
        precondition(score(restart,id) == 53 && restart.room(id)?.historyEdits?.count == current.historyEdits?.count)
        let other = restart.rooms.first { $0.title.hasSuffix("· 초대 후") }!
        precondition(score(restart, other.id) == 53)
        var bond = other.state
        bond.set(AIBond(source: a.id, target: b.id, kind: .trust, affinity: 74))
        try restart.editWorld(bond, roomID: other.id)
        var rejoin = restart.room(other.id)!
        rejoin.members.removeLast()
        try restart.storeRoom(rejoin)
        rejoin.members.append(b.id)
        try restart.storeRoom(rejoin)
        precondition(restart.room(other.id)!.state.bond(from: a.id, to: b.id).affinity == 74)
        var book = restart.memory
        for index in 0...AIMemoryBook.capacity {
            book.add(.init(kind: .event, text: "사건 \(index)"), owner: a.id, room: current, witnesses: [a.id], date: Date())
        }
        precondition(book.affinity(for: a.id, rooms: restart.archive.rooms) == 53)
        precondition(book.items.filter { $0.affinity == 0 }.count == AIMemoryBook.capacity)
        try restart.deleteMemory(for: a.id)
        precondition(score(restart,id) == 50 && score(restart,branch) == 50)
        print("PASS 극중 시간·선톡 분리 / 장면·관계 이력 / 리롤·분기·장면 전환·초대·재실행·160개 한도 호감도 보존")
    }

    @MainActor
    private static func storyClock() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let app = AIChatStore(directory: path, readKey: { "mock" }) { turn, _ in
            let first = #"[{"speaker":"haru","text":"응!","action":"고개를 든다.","state":{"time":"오후 8시 30분","place":"카페"}},{"speaker":"luka","text":"나도!","action":"웃는다.","state":{"time":"저녁 9시"}}]"#
            let alt = #"[{"speaker":"luka","text":"맞아.","action":"끄덕인다.","state":{"time":"밤 11시"}}]"#
            return try AIGemini.parse(payload(turn.alternativeTo == nil ? first : alt), status: 200, turn: turn)
        } assistant: { try await offline($0, $1) }
        let start = "오후 8시"
        for text in ["안녕", "지금 몇 시야?", "30분 뒤에 만나자", "30분 뒤?", "다음 날 아침에 갈래?", "(시계를 본다)", "(한 시간 뒤에 열릴 공연을 떠올린다)", "30분이 지났다고?", "오후 9시까지 기다려"] {
            precondition(AIStoryClock.cue(in: text, from: start) == nil, text)
        }
        precondition(AIStoryClock.cue(in: "(오후 8시) 안녕", from: "") == start)
        precondition(AIStoryClock.cue(in: "(다음 날 아침)", from: start) == "다음 날 아침")
        precondition(AIStoryClock.cue(in: "한 시간 반 뒤에 올게", from: start) == nil)
        precondition(AIStoryClock.cue(in: "(한 시간 뒤)", from: start) == "오후 9시")
        precondition(AIStoryClock.advancing("다음 날 00:15", by: 5) == "다음 날 00:20")
        precondition(AIStoryClock.immediateAction("30분 뒤, 고개를 든다.") == "고개를 든다.")
        precondition(AIStoryClock.immediateAction("30분 뒤에 올 버스를 기다린다.") == "30분 뒤에 올 버스를 기다린다.")
        precondition(AIStoryClock.cue(in: "30분이 지났다.", from: "23:45") == "다음 날 00:15")
        precondition(AIStoryClock.cue(in: "(5분 후)", from: "새벽 두 시") == "오전 2시 5분")
        precondition(AIStoryClock.advancing("저녁", by: 5) == "저녁 · 5분 뒤")
        let room = AIRoom(members: Array(app.profiles.prefix(2).map(\.id)), search: false, romance: AIRomance())
        try app.storeRoom(room)
        try app.editWorld(AIWorld(time: start), roomID: room.id)
        let request = try AIGemini.makeRequest(app.makeTurn(app.room(room.id)!), key: "fake")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let config = try JSONSerialization.data(withJSONObject: body["generationConfig"]!)
        precondition(!String(decoding: config, as: UTF8.self).contains(#""time""#))
        precondition(app.send("안녕", photo: nil, to: room.id))
        try await Task.sleep(for: .milliseconds(2100))
        let answered = app.room(room.id)!
        precondition(answered.messages.filter { $0.author != nil }.count == 2 && answered.state.place == "카페")
        precondition(answered.state.time == start && answered.previousStoryTime == nil)
        precondition(app.send("(5분 뒤) 이제 가자.", photo: nil, to: room.id))
        try await Task.sleep(for: .milliseconds(2100))
        let moved = app.room(room.id)!
        precondition(moved.state.time == "오후 8시 5분" && moved.previousStoryTime == start)
        let point = try app.savePoint(in: room.id, name: "카페")
        app.reroll(room.id)
        try await Task.sleep(for: .milliseconds(800))
        precondition(app.room(room.id)?.choices?.selected == 1 && app.room(room.id)?.state.time == moved.state.time)
        try app.selectAnswer(0, in: room.id)
        let branch = try app.loadPoint(point, from: room.id)
        app.nextScene(room.id, description: "다음 날 아침, 창가에 햇빛이 비친다.")
        let reopened = AIChatStore(directory: path, readKey: { nil })
        precondition(reopened.room(room.id)?.state.time == "다음 날 아침")
        precondition(reopened.room(branch)?.state.time == moved.state.time)
        print("PASS 극중 시계 고정 / 약속·질문 제외 / 시간 지문 1회 반영 / 단체·리롤·분기·장면 전환")
    }

    @MainActor
    private static func storyDays() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let app = AIChatStore(directory: path, readKey: { "mock" }) { turn, _ in
            let firstDay = turn.world.day == 1
            let note = firstDay ? AIMemoryNote(kind: .promise, text: "내일 도서관에서 만나기로 했다.") : nil
            let change = firstDay ? AIWorldChange(place: "식당", items: "뜨거운 찻잔", pose: "차를 따르는 중") : nil
            let text = firstDay ? "차 더 마실래?" : (turn.alternativeTo == nil ? "잘 잤어?" : "좋은 아침!")
            return AIResponse(replies: [AIReply(profile: turn.speakers[0], text: text, note: note, change: change)])
        } assistant: { try await offline($0, $1) }
        let person = app.profiles[0], other = app.profiles[1]
        let room = AIRoom(members: [person.id], search: false, romance: AIRomance(scene: "오후 8시, 찻집에서 만났다."))
        try app.storeRoom(room)
        let id = room.id
        for line in ["하루가 지났다고?", "다음 날 아침에 갈까?", "내일 보자", "이틀 뒤에 만나", "(어제 일을 떠올린다)"] {
            precondition(AIStoryClock.move(in: line, from: "오후 8시") == nil, line)
        }
        for (line, days) in [("하루가 지났다.", 1), ("(다음날 아침이 밝았다)", 1), ("(하룻밤이 지나고, 창문을 연다)", 1), ("(이틀 뒤 오전 9시)", 2),
                             ("사흘 후", 3), ("일주일 뒤", 7), ("(10일 후)", 10), ("(48시간 뒤)", 2)] {
            precondition(AIStoryClock.move(in: line, from: "오후 8시")?.days == days, line)
        }
        var midnight = AIWorld(time: "23:58", place: "집")
        midnight.moveClock(AIStoryClock.advance(midnight.time, by: 5))
        precondition(midnight.storyStamp == "2일차 · 00:03" && midnight.place == "집")
        midnight.moveClock(AIStoryClock.advance(midnight.time, by: 5))
        precondition(midnight.storyStamp == "2일차 · 00:08")
        precondition(app.send("내일 도서관에서 만나자", photo: nil, to: id))
        try await settle(app, id)
        let evening = app.room(id)!
        precondition(evening.state.day == 1 && evening.state.actors[person.id]?.items == "뜨거운 찻잔")
        let saved = try app.savePoint(in: id, name: "첫날")
        precondition(app.send("(다음 날 아침) 안녕", photo: nil, to: id))
        try await settle(app, id)
        let morning = app.room(id)!
        precondition(morning.state.storyStamp == "2일차 · 아침")
        precondition(morning.state.actors.isEmpty && morning.state.place.isEmpty)
        let turn = app.makeTurn(morning, forced: person.id)
        precondition(turn.timeline.current.map(\.text) == ["(다음 날 아침) 안녕", "잘 잤어?"])
        precondition(turn.timeline.past.last?["when"] == "어제 · 1일차 · 오후 8시")
        precondition(turn.memory.recalls[person.id]?.facts.first?.when == "어제 · 1일차 · 오후 8시")
        let request = try AIGemini.makeRequest(turn, key: "mock")
        let envelope = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let contents = envelope["contents"] as! [[String: Any]]
        let modelTurns = contents.filter { $0["role"] as? String == "model" }
        let modelText = String(decoding: try JSONSerialization.data(withJSONObject: modelTurns), as: UTF8.self)
        let raw = try body(request)
        precondition(raw.contains("차 더 마실래?") && !modelText.contains("차 더 마실래?"))
        precondition(modelText.contains("잘 잤어?") && !raw.contains("뜨거운 찻잔") && !raw.contains("찻집"))
        let ideas = try AIAssist.replies(turn, avoiding: []).content()
        precondition(ideas.contains("어제 · 1일차") && ideas.contains("오늘 2일차 · 아침"))
        precondition(morning.history(profiles: app.profiles, memories: app.memory.items)
            .contains { $0.changes.contains { $0.label == "극중 날짜" && $0.after == "2일차" } })
        app.reroll(id)
        try await settle(app, id)
        precondition(app.room(id)?.state.day == 2 && app.room(id)?.lastContent?.text == "좋은 아침!")
        try app.selectAnswer(0, in: id)
        precondition(app.send("(다음 날 아침) 좋은 아침", photo: nil, to: id))
        try await settle(app, id)
        let third = app.room(id)!
        precondition(third.state.day == 3 && third.previousStoryMoment?.day == 2)
        let older = app.makeTurn(third, forced: person.id)
        precondition(older.memory.recalls[person.id]?.facts.first?.when == "이틀 전 · 1일차 · 오후 8시")
        let branch = try app.loadPoint(saved, from: id)
        precondition(app.room(branch)?.state.day == 1)
        var manual = app.room(branch)!.state
        manual.time = "다음 날 오전 8시"
        try app.editWorld(manual, roomID: branch)
        manual = app.room(branch)!.state
        manual.advanceMinutes(5)
        try app.editWorld(manual, roomID: branch)
        precondition(app.room(branch)?.state.storyStamp == "2일차 · 오전 8시 5분")
        manual.copyClock(from: evening.state)
        try app.editWorld(manual, roomID: branch)
        app.nextScene(id, description: "일주일 뒤, 역에서 만났다.")
        let restart = AIChatStore(directory: path, readKey: { nil })
        precondition(restart.room(branch)?.state.day == 1)
        let later = restart.room(id)!
        precondition(later.state.day == 10 && later.state.localTime.isEmpty)
        let source = later.recapSource(memory: restart.memory, mode: .romance, user: "나", model: "test")!
        let recap = try AIAssist.recap(source).content()
        precondition(recap.contains("1일차 · 오후 8시") && recap.contains("3일차 · 아침"))
        precondition(restart.makeTurn(later).recapThrough == "7일 전 · 3일차 · 아침")

        var old = third
        old.world?.storyDay = nil
        for i in old.messages.indices { old.messages[i].worldAfter?.storyDay = nil }
        old.recoverStoryDays()
        old.recoverStoryDays()
        precondition(old.state.day == 3 && old.messages[2].worldAfter?.day == 2)
        old.members.append(other.id)
        old.messages[0].photo = UUID()
        let group = app.makeTurn(old)
        let groupText = try body(AIGemini.makeRequest(group, key: "mock"))
        precondition(groupText.contains("과거 첨부 생략") && groupText.contains("이틀 전 · 1일차"))
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let chat = AIRoom(members: old.members, messages: [
            AIMessage(date: yesterday, author: person.id, name: person.name, text: "내일 봐"),
            AIMessage(name: "나", text: "잘 잤어?")
        ])
        let online = app.makeTurn(chat)
        precondition(online.timeline.past.first?["when"]?.hasPrefix("어제") == true && online.timeline.current.count == 1)
        print("PASS 극중 일차·자정 / 어제와 이틀 전 기억 / 과거 사진·행동 분리 / 추천·요약·리롤·분기·구버전·온라인")
    }

    @MainActor
    private static func storyCalendar() throws {
        let base = "2024년 2월 28일 수요일 오후 10:10"
        let late = "2024년 2월 28일 수요일 오후 11:40"
        let tomorrow = "2024년 2월 29일 목요일 오전 9:00"
        precondition(AIStoryClock.advancing(base, by: 90) == late)
        precondition(AIStoryClock.cue(in: "(다음 날 오전 9:00)", from: late) == tomorrow)
        precondition(AIStoryClock.cue(in: "(오후 11:40)", from: base) == late)
        precondition(AIStoryClock.cue(in: "2024년 2월 29일에 보자", from: late) == nil)
        precondition(AIStoryClock.Stamp("2025년 2월 29일") == nil)
        precondition(AIStoryClock.arrival(in: "(내일 도서관에 도착하면 전화해)") == nil)
        var clock = AIWorld(time: "2024-12-31 23:58", place: "역")
        clock.advanceMinutes(5)
        precondition(clock.storyStamp == "2일차 · 2025년 1월 1일 수요일 00:03" && clock.place == "역")
        clock.nextDay()
        precondition(clock.storyStamp == "3일차 · 2025년 1월 2일 목요일" && clock.place.isEmpty)
        let profile = AIProfile(name: "봄", handle: "spring")
        let evening = AIWorld(time: base + " · 90분 뒤", place: "주방",
                              actors: [profile.id: AIActorState(items: "거품기", pose: "반죽 중")])
        var morning = evening
        morning.time = "2024년 2월 29일 수요일 오전 9:00 ·  다음날"
        morning.place = "시립 도서관"
        var wrong = morning
        wrong.place = "시립 도서관과 주방"
        let first = AIMessage(author: profile.id, name: profile.name, text: "(반죽을 젓는다.)\n내일 책을 가져갈게.", worldAfter: evening)
        let arrived = AIMessage(name: "나", text: "(도서관에 도착한다) 안녕", worldAfter: morning)
        let bad = AIMessage(author: profile.id, name: profile.name, text: "(거품기를 든다.)\n다 됐어!", worldAfter: wrong)
        var room = AIRoom(members: [profile.id], messages: [first, arrived, bad], romance: AIRomance(), world: wrong,
                          choices: AIAnswerChoices(messageID: bad.id, before: morning, unread: [arrived.id],
                                                   versions: [.init(text: bad.text, world: wrong, memories: [])]),
                          historyEdits: [.init(count: 1, world: evening), .init(count: 1, world: morning)])
        room.recoverStoryDays()
        room.recoverStoryDays()
        precondition(room.state.time == tomorrow && room.state.day == 2 && room.state.place == "시립 도서관")
        precondition(room.state.actors.isEmpty && room.choices?.before == room.state)
        precondition(room.messages.last?.text == bad.text && room.messages.last?.outOfScene == true)
        let turn = AITurn(room: room, members: [profile], user: "나", model: "mock", directory: .temporaryDirectory,
                          continuing: false)
        precondition(turn.timeline.current.map(\.id) == [arrived.id])
        let wire = try body(AIGemini.makeRequest(turn, key: "fake"))
        precondition(wire.contains("내일 책을 가져갈게") && wire.contains("어제 · 1일차") && wire.contains(tomorrow))
        precondition(!wire.contains("거품기") && !wire.contains("반죽을") && !wire.contains("주방"))
        var state = room.state
        state.apply(.init(place: "주방"), by: profile.id, turn: turn)
        precondition(state.place == "시립 도서관")
        print("PASS 달력·윤년·연도 전환 / 누적 분 / 과거 장면 분리 / 구버전 수동 편집 및 재생성")
    }

    @MainActor
    private static func replyClockRecovery() async throws {
        let night = "2024년 12월 31일 화요일 오후 9:10"
        let morning = "2025년 1월 1일 수요일 오전 8:00"
        for input in ["(하루 지나고)", "하루가 지난 후", "(하루가 지나고 나서 도서관에 도착한다)", "(24시간 뒤)", "하루 지나고 도서관에 도착한다"] {
            let move = AIStoryClock.move(in: input, from: night)
            precondition(move?.days == 1 && move?.time == "2025년 1월 1일 수요일 오후 9:10", input)
        }
        let cue = "(하루 지나고 오전 8:00 도서관에 도착한다) 안녕"
        precondition(AIStoryClock.arrival(in: cue) == "도서관")
        precondition(AIStoryClock.move(in: cue, from: night)?.time == morning)
        precondition(AIStoryClock.editedTime("2025-02-29 08:00", from: morning) == nil)
        precondition(AIStoryClock.editedTime("2025-03-01 27:99", from: morning) == nil)
        precondition(AIStoryClock.cue(in: "(한 시간 반 뒤)", from: morning)?.hasSuffix("오전 9:30") == true)
        for line in ["하루 지나고 보자", "(하루 지나고 만나기로 약속한다)", "하루가 지난 후에 갈래?", "(2024-12-31 09:00)"] {
            precondition(AIStoryClock.move(in: line, from: morning) == nil, line)
        }
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let p = AIProfile(name: "봄", handle: "spring")
        let yesterday = AIWorld(time: night, storyDay: 3, place: "주방")
        let today = AIWorld(time: morning, storyDay: 4, place: "도서관")
        var stale = yesterday
        stale.place = "도서관과 주방"
        stale.actors[p.id] = AIActorState(items: "거품기")
        let first = AIMessage(author: p.id, name: p.name, text: "내일 봐.", worldAfter: yesterday)
        let arrived = AIMessage(name: "나", text: cue, read: true, worldAfter: today)
        let wrong = AIMessage(author: p.id, name: p.name, text: "아직 반죽 중이야.", worldAfter: stale)
        let choices = AIAnswerChoices(messageID: wrong.id, before: stale, unread: [arrived.id], versions: [
            .init(text: "빵을 굽자.", world: stale, memories: [], outOfScene: true),
            .init(text: wrong.text, world: stale, memories: [])], selected: 1)
        let room = AIRoom(members: [p.id], messages: [first, arrived, wrong], romance: AIRomance(), world: stale,
                          choices: choices, historyEdits: [.init(count: 1, world: today),
                                                        .init(count: 3, world: stale, beforeReply: true)])
        var afterArrival = room
        afterArrival.historyEdits?.insert(.init(count: 2, world: today), at: 1)
        precondition(afterArrival.recoverStoryDays() && afterArrival.state == today)
        var deliberate = room
        deliberate.historyEdits?[1].explicitClock = true
        precondition(!deliberate.recoverStoryDays() && deliberate.state == stale)
        try JSONEncoder().encode(AIArchive(profiles: [p], rooms: [room])).write(to: path.appending(path: "conversations.json"))
        let app = AIChatStore(directory: path, readKey: { "mock" }) { turn, _ in
            precondition(turn.world == today && turn.timeline.current.map(\.id) == [arrived.id])
            precondition(turn.alternativeTo == "")
            return AIResponse(replies: [AIReply(profile: p, text: "좋은 아침!", change: .init(place: "주방"))])
        }
        let id = room.id
        let fixed = app.room(id)!
        precondition(fixed.state == today && fixed.choices?.before == today && fixed.messages.last?.outOfScene == true)
        precondition(fixed.messages.map(\.text) == room.messages.map(\.text) && fixed.previousStoryMoment == yesterday)
        try app.selectAnswer(0, in: id)
        try app.selectAnswer(1, in: id)
        app.reroll(id)
        try await settle(app, id)
        precondition(app.room(id)?.choices?.selected == 2 && app.room(id)?.state.place == "도서관")
        for n in [0, 2, 1, 2] {
            try app.selectAnswer(n, in: id)
            precondition(app.room(id)?.state.storyStamp == today.storyStamp)
        }
        var next = app.room(id)!.state
        next.shiftDays(1)
        precondition(next.day == 5 && next.place.isEmpty && next.actors.isEmpty && today.precedes(next))
        try app.editWorld(next, roomID: id)
        precondition(app.room(id)?.allowReroll == false)
        app.reroll(id)
        precondition(app.typing[id] == nil && app.room(id)?.lastContent?.worldAfter?.day == 4)
        let reopened = AIChatStore(directory: path, readKey: { nil })
        precondition(reopened.room(id)?.state == next)
        reopened.nextScene(id, description: "하루 지나고, 도서관에서 만난다.")
        precondition(reopened.room(id)?.state.day == 6 && reopened.room(id)?.state.time.hasPrefix("2025년 1월 3일") == true)
        print("PASS 답변 날짜 역행 복구 / 이전 후보 2개·새 답변·재실행 / 명시적 복원 유지 / 하루 지나고·연말·도착 지문")
    }

    @MainActor
    private static func contactRules() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mock = MockChat()
        let app = AIChatStore(directory: folder, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400 + 12 * 3600)
        let person = app.profiles.first!
        let messages = [AIMessage(name: "나", text: "잘 지내?", read: true),
                        AIMessage(author: person.id, name: person.name, text: "응!")]
        var r = AIRoom(members: [person.id], messages: messages)
        try app.storeRoom(r)
        precondition(app.checkContact(now: now) == nil)
        r.contact = .quick
        try app.storeRoom(r)
        precondition(app.checkContact(now: now.addingTimeInterval(-10 * 3600)) == nil)
        precondition(app.checkContact(now: now) == r.id && app.checkContact(now: now) == nil)
        try await Task.sleep(for: .milliseconds(1200))
        let calls = await mock.turns
        precondition(calls.count == 1 && calls.first?.proactive == true && calls.first?.speakers.count == 1)
        let text = String(decoding: try AIGemini.makeRequest(calls[0], key: "mock").httpBody!, as: UTF8.self)
        precondition(text.contains("먼저 연락해") && app.room(r.id)?.messages.last?.proactive == true)
        let again = AIChatStore(directory: folder, readKey: { "fake" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        precondition(again.checkContact(now: now.addingTimeInterval(600)) == nil)
        for index in 1...3 {
            let next = AIRoom(members: [person.id], messages: messages, contact: .quick)
            try again.storeRoom(next)
            let contacted = again.checkContact(now: now.addingTimeInterval(Double(600 * index)))
            precondition((contacted != nil) == (index < 3))
            if let contacted { again.stop(contacted) }
        }
        print("PASS 선톡 선택·야간 제외 / 한 번 발송 / 재실행·하루 한도 / 자문자답 방지")
    }

    @MainActor
    private static func freeChat() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let store = AIChatStore(directory: base, readKey: { "test" }, transport: { turn, _ in try await mock.reply(turn) }, assistant: offline)
        let own = AIProfile(name: "내 친구", handle: "memcho", persona: "느긋하게", voice: "마실 거부터 고르자", nickname: "팀장님")
        try store.storeProfile(own, photo: nil)
        let ordinary = try store.freeChat(with: own.id, romance: false)
        let personal = try store.freeChat(with: own.id, romance: true)
        let empty = store.room(personal)!
        precondition(ordinary != personal && empty.usesActions && !empty.search)
        precondition(!store.room(ordinary)!.usesActions)
        precondition(empty.messages.isEmpty && empty.romance?.relationship == "" && empty.romance?.scene == "")
        let reopen = try store.freeChat(with: own.id, romance: true)
        precondition(reopen == personal)
        let new = try store.freeChat(with: own.id, romance: true, fresh: true)
        precondition(new != reopen && store.room(new)!.messages.isEmpty)
        store.resume(personal)
        store.resume(personal)
        try await Task.sleep(for: .milliseconds(1200))
        let calls = await mock.turns
        precondition(calls.count == 1 && calls[0].messages.isEmpty && !calls[0].continuing)
        let opening = try AIGemini.makeRequest(calls[0], key: "test")
        let raw = String(decoding: opening.httpBody!, as: UTF8.self)
        precondition(raw.contains("먼저 말을 걸어") && raw.contains("팀장님") && raw.contains("마실 거부터 고르자"))
        precondition(!raw.contains("서로 호감을 느끼는 사이") && !raw.contains("마지막 사용자 메시지에 답장해"))
        precondition(store.room(personal)?.messages.count == 1 && store.room(personal)?.messages.first?.author == own.id)
        // 첫마디를 보낸 AI가 '장면 이어가기'로 자기 말에 답하던 경로.
        let direct = store.room(personal)!
        precondition(!store.canResume(direct) && store.makeTurn(direct).speakers.isEmpty)
        store.resume(personal)
        precondition(store.typing[personal] == nil)
        var conversation = direct
        conversation.messages.append(AIMessage(name: "나", text: "안녕, 이제 끝났어?"))
        let followUp = try AIGemini.makeRequest(store.makeTurn(conversation), key: "test")
        let body = try JSONSerialization.jsonObject(with: followUp.httpBody!) as! [String: Any]
        let contents = body["contents"] as! [[String: Any]]
        precondition(contents.compactMap { $0["role"] as? String } == ["user", "model", "user"])
        let modelParts = contents[1]["parts"] as! [[String: String]]
        precondition(modelParts[0]["text"]!.contains("좋아!") && !modelParts[0]["text"]!.contains("이제 끝났어"))
        let scene = AIMessage(name: "장면 전환", text: "다음 날", chapter: .transition)
        conversation.messages.append(scene)
        precondition(store.canResume(conversation) && store.makeTurn(conversation).speakers.count == 1)
        print("PASS 1:1 자문자답 차단 / 실제 화자 분리 / 장면 전환 / 단체방 화자 교대")
        let story = AIRomanceStory.all[0]
        let fixed = try store.beginStory(story, settings: story.settings)
        let free = try store.freeChat(with: store.room(fixed)!.members[0], romance: true)
        precondition(free != fixed && store.room(free)!.messages.isEmpty)
        let library = AICharacter.all
        precondition(library.count == 17 && Set(library.map(\.id)).count == 17)
        precondition(Set(library.map(\.series)) == Set(AICharacter.seriesNames))
        for name in ["타냐 데그라챠프", "멤쵸", "MEMCHO", "미야코", "카나", "이치고", "주술회전"] {
            precondition(library.contains { $0.matches(name) })
        }
        for character in library {
            let p = try store.addCharacter(character)
            precondition(!p.persona.isEmpty && p.voice != nil && p.isAdult == character.adult && p.portraitID == character.id)
        }
        let mem = library.first { $0.id == "memcho" }!
        var edited = try store.addCharacter(mem)
        precondition(edited.handle == "memcho_2")
        edited.name = "내가 고친 이름"
        let customPhoto = Data([1, 2, 3])
        try store.storeProfile(edited, photo: customPhoto)
        let again = try store.addCharacter(mem)
        precondition(again.id == edited.id && again.name == edited.name)
        precondition(again.portraitID == nil && again.avatar != nil && own.portraitID == nil)
        let storedPhoto = try Data(contentsOf: AITurn.file(again.avatar!, at: base))
        precondition(storedPhoto == customPhoto)
        var reset = again
        reset.avatar = nil
        reset.useSymbol = true
        precondition(reset.portraitID == nil)
        reset.useSymbol = nil
        precondition(reset.portraitID == "memcho")
        let originalCount = store.archive.profiles.count
        for id in ["tanya", "kana"] {
            let p = try store.addCharacter(library.first { $0.id == id }!)
            _ = try store.freeChat(with: p.id, romance: false)
            let sceneID = try store.freeChat(with: p.id, romance: true)
            precondition(store.room(sceneID)?.romance != nil && p.playMode == .roleplay)
            let mention = AIMessage(name: "나", text: again.mention)
            let mixed = AIRoom(members: [p.id, again.id], messages: [mention],
                               romance: AIRomance(level: .adult, style: .scene, relationship: "탐정단 동료"))
            try store.storeRoom(mixed)
            precondition(store.room(mixed.id)?.romance?.level == .glance)
            // 저장하기 전의 값을 사용하더라도 참여자 전체를 기준으로 지침을 만든다.
            let turn = AITurn(room: mixed, members: [p, again], user: "me", model: "gemini-3.8-flash", directory: base, continuing: false)
            precondition(turn.speakers.map(\.id) == [again.id] && turn.playMode == .roleplay)
            let request = try AIGemini.makeRequest(turn, key: "test")
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            precondition(body.contains("탐정단 동료") && body.contains("단체 스토리") && body.contains("비성적인"))
            precondition(turn.usesActions && !body.contains("개인 스토리") && !body.contains("각자 다른 장소에서 온라인"))
            precondition(!body.contains("친밀도 상한") && !body.contains(AIRomanceLevel.adult.detail))
            var change = AIRoom(members: [again.id], messages: [AIMessage(name: "나", text: "이전 장면", photo: UUID())],
                                romance: AIRomance(level: .adult))
            try store.storeRoom(change)
            change.members.append(p.id)
            try store.storeRoom(change)
            let cut = store.room(change.id)!
            precondition(cut.messages.count == 3 && cut.lastContent?.chapter == .transition && cut.messages.last?.membership == .invited)
            let next = AITurn(room: cut, members: store.members(cut), user: "me", model: "gemini-3.8-flash", directory: base, continuing: true)
            precondition(next.afterCut && next.messages.count == 1 && next.messages.first?.photo == nil)
        }
        let restored = AIChatStore(directory: base, readKey: { nil })
        precondition(restored.archive.profiles.count == originalCount && restored.profile(own.id)?.nickname == "팀장님")
        precondition(restored.profile(again.id)?.name == edited.name)
        precondition(restored.profile(again.id)?.avatar == again.avatar)
        print("PASS 자유 대화와 시나리오 분리 / 첫마디 한 번 / 17개 프로필 검색·수정·저장 / 기본 프사와 직접 지정한 사진 / 자유 역할극·초대·장면 분리")
    }

    @MainActor
    private static func builtInManagement() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = AIChatStore(directory: base, readKey: { "mock" })
        let item = AICharacter.all[1]
        let builtIn = try store.addCharacter(item)
        let key = builtIn.builtInKey!
        try store.storeProfile(builtIn, photo: Data([2]))
        let avatar = AITurn.file(store.profile(builtIn.id)!.avatar!, at: base)
        let person = AIProfile(name: builtIn.name, handle: builtIn.handle.uppercased(), knowledge: "내 기억")
        try store.storeProfile(person, photo: Data([3]))
        let mine = store.profile(person.id)!
        precondition(mine.handle.lowercased() == builtIn.handle + "_2" && mine.builtInKey == nil)
        let ownRoom = try store.freeChat(with: mine.id, romance: false)
        let direct = try store.freeChat(with: builtIn.id, romance: false)
        let group = AIRoom(members: [mine.id, builtIn.id],
                           messages: [AIMessage(author: builtIn.id, name: builtIn.name, text: "기록")])
        try store.storeRoom(group)
        precondition(store.send("사진", photo: Data([4]), to: direct))
        let photo = AITurn.file(store.room(direct)!.messages[0].photo!, at: base)
        try store.setEnabled(false, keys: [key])
        precondition(store.room(direct) == nil && store.typing[direct] == nil && store.profile(builtIn.id) == nil)
        precondition(store.members(group).map(\.id) == [mine.id] && !store.send("중단", photo: nil, to: direct))
        do { _ = try store.addCharacter(item); fatalError() } catch is AIChatStore.ValidationError {}
        let loaded = AIChatStore(directory: base, readKey: { nil })
        precondition(loaded.room(direct) == nil && loaded.profile(mine.id)?.knowledge == "내 기억")
        try loaded.setEnabled(true, keys: [key])
        precondition(loaded.room(direct)?.messages.count == 1 && loaded.members(group).count == 2)
        try loaded.setEnabled(false, keys: [key])
        try loaded.deleteBuiltIn(key)
        try loaded.setEnabled(true, keys: [key])
        let final = AIChatStore(directory: base, readKey: { nil })
        precondition(final.archive.profiles.allSatisfy { $0.id != builtIn.id } && !final.archive.enabled(key))
        precondition(final.trash.count == 1 && final.recoverableDefaults.isEmpty)
        precondition(FileManager.default.fileExists(atPath: avatar.path) && FileManager.default.fileExists(atPath: photo.path))
        try final.purgeTrash(final.trash[0].id)
        precondition(!FileManager.default.fileExists(atPath: avatar.path) && !FileManager.default.fileExists(atPath: photo.path))
        precondition(final.room(group.id)?.messages.count == 2 && final.room(group.id)?.members == [mine.id])
        precondition(final.room(group.id)?.messages.last?.text == "\(builtIn.name) (\(builtIn.mention))님이 나갔습니다.")
        let reopened = try final.freeChat(with: mine.id, romance: false)
        precondition(reopened == ownRoom && final.profile(mine.id)?.avatar == mine.avatar)
        let story = AIRomanceStory.all[0]
        try final.deleteBuiltIn(story.profile.builtInKey!)
        do { _ = try final.beginStory(story, settings: story.settings); fatalError() } catch is AIChatStore.ValidationError {}
        let keys = Set(final.archive.profiles.compactMap(\.builtInKey))
        try final.setEnabled(false, keys: keys)
        precondition(final.profiles.map(\.id) == [mine.id])
        try final.resetDefault(key)
        let fresh = try final.addCharacter(item)
        precondition(fresh.id != builtIn.id && fresh.avatar == nil && fresh.handle != mine.handle)
        precondition(final.room(direct) == nil && final.archive.enabled(key))
        print("PASS 기본 AI 끄기·복구·영구 삭제 / 중복 계정 분리 / 단체방 보존 / 사진 삭제 / 재실행")
    }

    @MainActor
    private static func trashRecovery() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let app = AIChatStore(directory: base, readKey: { "mock" }) { turn, _ in
            AIResponse(replies: [.init(profile: turn.speakers[0], text: "알겠어",
                                      note: .init(kind: .relationship, text: "마음을 털어놓았다", affinity: 3))])
        } assistant: { try await offline($0, $1) }
        let p = AIProfile(name: "가을", handle: "fall", persona: "과묵하다")
        try app.storeProfile(p, photo: Data([3]))
        let account = app.profile(p.id)!
        let friend = app.profiles.last!
        let group = AIRoom(members: [p.id, friend.id])
        try app.storeRoom(group)
        let room = try app.freeChat(with: p.id, romance: true)
        let another = try app.freeChat(with: p.id, romance: false)
        precondition(app.send("(다음 날 아침) 이야기하자", photo: nil, to: room))
        try await settle(app, room)
        let note = app.memory.items.first!.id
        let point = try app.savePoint(in: room, name: "아침")
        try app.setMemory(false, for: p.id)
        precondition(app.send("사진", photo: Data([9]), to: another))
        let photo = AITurn.file(app.room(another)!.lastContent!.photo!, at: base)
        try app.removeProfile(p)
        precondition(app.trash.count == 1 && app.trash[0].rooms.count == 2 && app.typing[another] == nil)
        precondition(app.room(room) == nil && app.profile(p.id) == nil && app.memory.items.isEmpty)
        precondition(app.room(group.id)?.members == [friend.id] && app.room(group.id)?.messages.last?.membership == .left)
        precondition(FileManager.default.fileExists(atPath: photo.path))
        let sameName = AIProfile(name: p.name, handle: p.handle)
        try app.storeProfile(sameName, photo: nil)
        let loaded = AIChatStore(directory: base, readKey: { nil })
        let item = loaded.trash[0]
        try loaded.restoreTrash(item.id)
        try loaded.restoreTrash(item.id)
        precondition(loaded.trash.isEmpty && loaded.profile(p.id)?.avatar == account.avatar)
        precondition(loaded.profile(p.id)?.handle == "fall_2" && loaded.profile(sameName.id)?.handle == "fall")
        precondition(loaded.profile(p.id)?.persona == p.persona && loaded.memory.paused.contains(p.id))
        precondition(loaded.room(room)?.state.day == 2 && loaded.room(room)?.saves?.first?.id == point)
        precondition(loaded.memory.items.map(\.id) == [note] && loaded.memory.affinity(for: p.id, rooms: loaded.archive.rooms) == 53)
        precondition(loaded.room(group.id)?.messages.last?.membership == .invited && loaded.room(group.id)?.members.contains(p.id) == true)
        loaded.removeRoom(room)
        let hidden = loaded.trash[0].id
        precondition(loaded.memory.items.isEmpty && loaded.room(room) == nil)
        try loaded.removeProfile(loaded.profile(p.id)!)
        let removed = loaded.trash[0].id
        do { try loaded.restoreTrash(hidden); fatalError() } catch is AIChatStore.ValidationError {}
        do { try loaded.purgeTrash(removed); fatalError() } catch is AIChatStore.ValidationError {}
        try loaded.restoreTrash(removed)
        precondition(loaded.memory.items.isEmpty)
        try loaded.restoreTrash(hidden)
        precondition(loaded.room(room)?.saves?.count == 1 && loaded.memory.items.map(\.id) == [note])
        loaded.removeRoom(room)
        try loaded.deleteMemory(for: p.id)
        try loaded.restoreTrash(loaded.trash[0].id)
        precondition(loaded.memory.items.isEmpty && loaded.room(room)?.choices == nil)
        let builtIn = try loaded.addCharacter(AICharacter.all[0])
        let key = builtIn.builtInKey!
        try loaded.deleteBuiltIn(key)
        try loaded.restoreTrash(loaded.trash[0].id)
        precondition(loaded.archive.enabled(key) && loaded.profile(builtIn.id)?.name == builtIn.name)
        print("PASS 계정·채팅방 복구 / 중복 이름 / 재실행·단체방 / 첨부·호감도·저장본 / 별도 삭제한 기억 제외")
    }

    @MainActor
    private static func longTermMemory() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = AIChatStore(directory: base, readKey: { "mock" }) { turn, _ in
            let lines: String
            if turn.members.count == 1 {
                lines = #"[{"speaker":"haru","text":"좋아!","memory":"하루와 사용자가 서로 마음을 확인함","kind":"relationship","affinity":22}]"#
            } else {
                lines = #"[{"speaker":"fake","text":"누구?","kind":"event","memory":"가짜"},{"speaker":"luka","text":"일곱 시에 보자!","kind":"promise","memory":"토요일에 함께 레코드 가게 가기로 함"}]"#
            }
            let reply = try AIGemini.parse(payload(lines), status: 200, turn: turn)
            precondition(reply.replies.count == 1 && !reply.replies[0].text.contains("memory"))
            return reply
        } assistant: { try await offline($0, $1) }
        var a = store.profiles[0]
        let b = store.profiles[1]
        let c = store.profiles[2]
        a.knowledge = "직접 입력한 기억"
        try store.storeProfile(a, photo: nil)
        let group = AIRoom(members: [a.id, b.id])
        try store.storeRoom(group)
        let privateID = try store.freeChat(with: a.id, romance: false)
        let another = try store.freeChat(with: a.id, romance: true)
        let otherID = try store.freeChat(with: b.id, romance: false)
        let copy = AIProfile(name: a.name, handle: a.handle)
        try store.storeProfile(copy, photo: nil)
        let copyID = try store.freeChat(with: copy.id, romance: false)
        func body(_ id: UUID) throws -> String {
            let request = try AIGemini.makeRequest(store.makeTurn(store.room(id)!), key: "mock")
            return String(decoding: request.httpBody!, as: UTF8.self)
        }
        precondition(store.memory.enabled && store.memory.items.isEmpty)
        precondition(store.send("@luka 토요일에 레코드 가게에서 만나자", photo: nil, to: group.id))
        let pending = try body(group.id)
        precondition(pending.contains("affinity") && pending.contains("googleSearch"))
        try await Task.sleep(for: .milliseconds(1250))
        let personal = try body(privateID)
        let other = try body(otherID)
        let duplicate = try body(copyID)
        precondition(personal.contains("레코드") && other.contains("레코드") && !duplicate.contains("레코드"))
        precondition(!personal.contains("가짜") && !other.contains("가짜"))
        let withheld = AIRoom(members: [a.id, c.id], messages: [AIMessage(name: "나", text: "@haru")])
        try store.storeRoom(withheld)
        let outsider = try body(withheld.id)
        precondition(!outsider.contains("레코드"))
        precondition(store.send("마음을 확인했어", photo: nil, to: privateID))
        try await Task.sleep(for: .milliseconds(1150))
        let recall = store.makeTurn(store.room(another)!).memory.recalls[a.id]
        precondition(recall?.affinity == 53 && recall?.facts.contains { $0.text.contains("마음") } == true)
        let groupPrompt = try body(group.id)
        precondition(!groupPrompt.contains("마음을 확인"))
        try store.setMemory(false, for: a.id)
        let paused = try body(another)
        precondition(!paused.contains("레코드") && !paused.contains("직접 입력한 기억"))
        try store.setMemory(true, for: a.id)
        var draft = store.room(group.id)!
        draft.memoryEnabled = false
        try store.storeRoom(draft)
        let noSource = try body(another)
        precondition(!noSource.contains("레코드") && noSource.contains("마음을 확인"))
        draft.memoryEnabled = true
        try store.storeRoom(draft)
        var entry = store.memory.items.first { $0.owner == a.id && $0.kind == .relationship }!
        entry.text = "기억 수정 완료"
        entry.affinity = -2
        try store.editMemory(entry)
        let edited = try body(another)
        precondition(edited.contains("기억 수정 완료") && !edited.contains("마음을 확인"))
        try store.setMemory(false)
        let off = try body(another)
        precondition(!off.contains("기억 수정 완료") && !off.contains("직접 입력한 기억"))
        try store.setMemory(true)
        let reloaded = AIChatStore(directory: base, readKey: { nil })
        precondition(reloaded.makeTurn(reloaded.room(another)!).memory.recalls[a.id]?.affinity == 48)
        try reloaded.deleteMemory(for: a.id, id: entry.id)
        reloaded.removeRoom(group.id)
        let cleared = AIChatStore(directory: base, readKey: { nil })
        precondition(cleared.memory.items.isEmpty && cleared.room(privateID)?.messages.count == 2)
        print("PASS 장기기억 기본 켜짐 / 단체에서 개인으로 회상 / 타인·동명 계정 격리 / 호감·수정·삭제·방별 중단")
    }

    @MainActor
    private static func settle(_ store: AIChatStore, _ id: UUID) async throws {
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if store.typing[id] == nil && store.ideas[id]?.loading != true { return }
        }
        fatalError("응답이 끝나지 않았습니다.")
    }

    private static func body(_ request: URLRequest) throws -> String {
        // JSONSerialization은 슬래시를 이스케이프하므로 원문과 비교할 수 있게 되돌린다.
        String(decoding: request.httpBody!, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
    }

    @MainActor
    private static func storyRecap() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let helper = MockAssistant()
        let store = AIChatStore(directory: base, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) },
                                assistant: { item, _ in try await helper.answer(item) })
        let p = store.profiles[0]
        let other = store.profiles[1]
        var room = AIRoom(members: [p.id], search: false, romance: AIRomance(relationship: "오랜 친구", scene: "비 오는 역"))
        room.world = AIWorld(time: "오후 7시", place: "역 대합실")
        try store.storeRoom(room)
        func say(_ text: String) async throws -> AITurn {
            precondition(store.send(text, photo: nil, to: room.id))
            try await settle(store, room.id)
            return await mock.turns.last!
        }
        func sources() async -> [AIRecapSource] {
            await helper.items.compactMap { if case .recap(let value) = $0 { value } else { nil } }
        }
        let first = try await say("토요일에 식당에서 만나기로 했어")
        var all = await sources()
        precondition(first.recap == nil && all.isEmpty)

        // 장면을 넘긴 뒤 첫 요청에서 한 번만 요약하고 다음부터는 저장한 글을 쓴다.
        store.nextScene(room.id, description: "다음 날 아침, 창가에 햇빛이 비친다.")
        all = await sources()
        precondition(all.isEmpty)
        let second = try await say("잘 잤어?")
        all = await sources()
        precondition(all.count == 1 && all[0].messages.map(\.text) == ["토요일에 식당에서 만나기로 했어", "좋아!"])
        precondition(all[0].previous.isEmpty && all[0].scene == "비 오는 역" && all[0].place == "역 대합실" && all[0].time == "오후 7시")
        precondition(all[0].notes.contains { $0.contains("만나기로") })
        precondition(second.recap?.text == "도진과 토요일에 식당에서 만나기로 했다." && second.recap?.members == [p.id])
        let request = try body(AIGemini.makeRequest(second, key: "mock"))
        precondition(request.contains("지난 이야기 요약") && request.contains("도진과 토요일") && !request.contains(#"\"knownOnlyTo\""#))
        precondition(second.messages.first?.chapter == .transition && !second.messages.contains { $0.text.contains("식당") })
        let summary = try body(AIGemini.assistRequest(.recap(all[0]), key: "mock"))
        precondition(summary.contains("역 대합실") && summary.contains("오랜 친구") && !summary.contains("responseJsonSchema"))
        _ = try await say("아침 먹자")
        all = await sources()
        precondition(all.count == 1)
        store.reroll(room.id)
        try await settle(store, room.id)
        let rolled = await mock.turns.last!
        precondition(rolled.alternativeTo != nil && rolled.recap == second.recap)

        // 다음 장면의 요약에는 이전 요약과 새 장면만 들어간다.
        await helper.set(recap: .success("둘은 아침을 함께 먹었다."))
        store.nextScene(room.id, description: "일주일 뒤, 기다리던 연락이 온다.")
        let third = try await say("오랜만이야")
        all = await sources()
        precondition(all.count == 2 && all[1].previous.contains("도진과 토요일") && all[1].scene.isEmpty)
        precondition(all[1].messages.first?.text == "잘 잤어?" && third.recap?.text == "둘은 아침을 함께 먹었다.")

        // 장면을 연달아 넘겨도 아직 정리하지 않은 앞 장면을 빠뜨리지 않는다.
        store.nextScene(room.id, description: "잠시 뒤, 다시 둘러앉은 자리.")
        store.nextScene(room.id, description: "다음 날")
        store.resume(room.id)
        try await settle(store, room.id)
        all = await sources()
        let resumed = await mock.turns.last!
        precondition(all.count == 3 && all[2].messages.first?.text == "오랜만이야")
        precondition(all[2].previous.contains("아침") && resumed.recap?.text.contains("아침") == true)
        store.nextScene(room.id, description: "다음 날")
        store.nextScene(room.id, description: "다음 날")
        store.resume(room.id)
        try await settle(store, room.id)
        // 마지막 장면에는 AI의 첫마디만 있었고, 그 한 장면만 새로 정리한다.
        all = await sources()
        precondition(all.count == 4 && all[3].messages.map(\.text) == ["좋아!"] && all[3].previous.contains("아침"))

        // 거절된 말은 요약에도 보내지 않는다. 요약까지 거절되면 아는 내용으로 이어 가고 다시 요청하지 않는다.
        let before = all.count
        _ = try await say("내 취미는 별자리 관측이야")
        precondition(store.send("거부", photo: nil, to: room.id))
        try await settle(store, room.id)
        precondition(store.room(room.id)!.messages.last?.chapter == .unavailable)
        await helper.set(recap: .failure(.rejected))
        let refused = try await say("다시 얘기하자")
        all = await sources()
        precondition(all.count == before + 1 && !all.last!.messages.contains { $0.text == "거부" })
        precondition(refused.recap?.text.contains("별자리") == true)
        _ = try await say("응")
        all = await sources()
        precondition(all.count == before + 1)

        // 연결 문제는 답장을 막지 않고 다음 요청에서 다시 요약한다.
        store.nextScene(room.id, description: "사흘 뒤")
        await helper.set(recap: .failure(.quota))
        let partial = try await say("안녕")
        precondition(partial.recap?.text.contains("별자리") == true && store.room(room.id)!.messages.last?.author == p.id)
        await helper.set(recap: .success("별자리를 함께 보기로 했다."))
        let retried = try await say("하늘 맑다")
        precondition(retried.recap?.text == "별자리를 함께 보기로 했다.")

        // 32개를 넘겨 장면 표시가 밀려나도 요약은 남고, 저장 후 다시 열어도 같다.
        let reopened = AIChatStore(directory: base, readKey: { nil })
        var long = reopened.room(room.id)!
        for i in 0..<41 { long.messages.append(AIMessage(author: i % 2 == 0 ? nil : p.id, name: "대화", text: "메시지 \(i)")) }
        let later = reopened.makeTurn(long)
        precondition(later.messages.count == 32 && later.messages.allSatisfy { $0.chapter == nil } && later.recap == retried.recap)
        let laterBody = try body(AIGemini.makeRequest(later, key: "mock"))
        precondition(laterBody.contains("별자리를 함께 보기로"))

        // 나중에 합류한 인물에게는 누가 아는 이야기인지 구분한다.
        var invited = store.room(room.id)!
        invited.members.append(other.id)
        try store.storeRoom(invited)
        let group = store.makeTurn(store.room(room.id)!)
        let groupBody = try body(AIGemini.makeRequest(group, key: "mock"))
        precondition(group.recap != nil && groupBody.contains(#"\"knownOnlyTo\""#) && groupBody.contains(p.mention))

        // 미성년 인물이 합류하면 요약을 만들거나 보내지 않는다.
        let minor = try store.addCharacter(AICharacter.all.first { $0.id == "tanya" }!)
        var mixed = store.room(room.id)!
        mixed.members.append(minor.id)
        try store.storeRoom(mixed)
        let count = await sources().count
        let safe = try await say("모두 안녕")
        all = await sources()
        precondition(safe.playMode == .roleplay && safe.afterCut && safe.recap == nil && all.count == count)
        let safeBody = try body(AIGemini.makeRequest(safe, key: "mock"))
        precondition(!safeBody.contains("별자리"))
        // 로맨스를 끈 뒤 초대해 전환 표시가 없는 방에서도 마찬가지다.
        for made in [true, false] {
            var plain = AIRoom(members: [p.id], messages: [
                AIMessage(name: "나", text: "둘만의 장면", read: true),
                AIMessage(name: "장면 전환", text: "다음 날", chapter: .transition,
                          recap: made ? AIRecap(text: "둘만의 요약", members: [p.id]) : nil)])
            try store.storeRoom(plain)
            plain.members.append(minor.id)
            try store.storeRoom(plain)
            let saved = store.room(plain.id)!
            precondition(store.makeTurn(saved).recap == nil)
            precondition(saved.recapSource(memory: store.memory, mode: .roleplay, user: "나", model: "test") == nil)
        }
        print("PASS 장면 전환 뒤 지난 이야기 / 요약 누적·재사용·재실행 / 거절·한도 대비 / 합류 시점 구분 / 미성년 합류 시 차단")
    }

    @MainActor
    private static func replyIdeas() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let mock = MockChat()
        let helper = MockAssistant()
        let store = AIChatStore(directory: base, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) },
                                assistant: { item, _ in try await helper.answer(item) })
        let a = store.profiles[0], b = store.profiles[1]
        let minor = try store.addCharacter(AICharacter.all.first { $0.id == "tanya" }!)
        func reply(_ text: String, by p: AIProfile) -> AIMessage { AIMessage(author: p.id, name: p.name, text: text) }
        func asked() async -> (turn: AITurn, avoiding: [String])? {
            for item in await helper.items.reversed() { if case .replies(let turn, let shown) = item { return (turn, shown) } }
            return nil
        }
        let mine = AIMessage(name: "나", text: "오늘 뭐 했어요?", read: true)
        let romance = AIRomance(level: .kiss, relationship: "썸 타는 사이", role: "사진작가", boundaries: "반말은 나중에")
        let plain = AIRoom(members: [a.id], messages: [mine, reply("산책!", by: a)])
        let story = AIRoom(members: [a.id], search: false, messages: [mine, reply("(우산을 편다.)\n같이 쓸래?", by: a)], romance: romance)
        var online = romance
        online.style = .chat
        let chat = AIRoom(members: [a.id, b.id], search: false, messages: [mine, reply("다들 뭐 해?", by: b)], romance: online)
        let scene = AIRoom(members: [a.id, b.id], search: false, messages: [mine, reply("(문을 연다.)\n들어와", by: b)], romance: romance)
        let young = AIRoom(members: [minor.id], search: false, messages: [mine, reply("보고하십시오", by: minor)], romance: romance)
        for room in [plain, story, chat, scene, young] {
            try store.storeRoom(room)
            let count = store.room(room.id)!.messages.count
            precondition(store.canSuggest(store.room(room.id)!))
            store.suggestReplies(room.id)
            precondition(store.ideas[room.id]?.loading == true)
            try await settle(store, room.id)
            let now = store.room(room.id)!
            precondition(store.ideas(for: now)?.lines == ["좋아", "같이 가자", "조금 천천히"] && now.messages.count == count)
            let item = await asked()!
            let request = try body(AIGemini.assistRequest(.replies(item.turn, avoiding: item.avoiding), key: "mock"))
            precondition(request.contains("오늘 뭐 했어요?") && request.contains("\"minItems\":3") && request.contains("\"maxItems\":3"))
            precondition(request.contains("\"action\"") == now.usesActions)
            let adult = now.id == story.id || now.id == chat.id || now.id == scene.id
            precondition(request.contains("친밀도 상한은 3/5") == adult && request.contains("미성년자로 보이는") == adult)
            precondition(request.contains("비성적인") == (now.id == young.id))
            precondition(request.contains("반말은 나중에") == (now.romance != nil) && request.contains("@계정") == now.isGroup)
        }

        // 다시 추천은 이미 본 후보를 피하고, 대화가 바뀌면 이전 추천을 치운다.
        store.suggestReplies(story.id)
        try await settle(store, story.id)
        let again = await asked()!
        precondition(again.avoiding == ["좋아", "같이 가자", "조금 천천히"])
        store.suggestReplies(story.id)
        precondition(store.send("좋아", photo: nil, to: story.id) && store.ideas[story.id] == nil)
        precondition(!store.canSuggest(store.room(story.id)!))
        try await settle(store, story.id)
        precondition(store.ideas[story.id] == nil && store.canSuggest(store.room(story.id)!))
        store.suggestReplies(story.id)
        try await settle(store, story.id)
        store.reroll(story.id)
        precondition(store.ideas(for: store.room(story.id)!) == nil)
        try await settle(store, story.id)
        store.suggestReplies(story.id)
        try await settle(store, story.id)
        var changed = store.room(story.id)!
        changed.romance?.level = .glance
        try store.storeRoom(changed)
        precondition(store.ideas[story.id] == nil)

        // 거절되어도 장면을 넘기지 않고 대화를 그대로 둔다.
        let count = store.room(story.id)!.messages.count
        await helper.set(replies: .failure(.rejected))
        store.suggestReplies(story.id)
        try await settle(store, story.id)
        precondition(store.ideas[story.id]?.failure?.contains("추천을 만들지 못했어요") == true)
        precondition(store.room(story.id)!.messages.count == count && store.failures[story.id] == nil)
        store.hideIdeas(story.id)
        precondition(store.ideas[story.id] == nil)
        // 새 장면에서도 지난 이야기를 참고해 첫마디를 추천한다.
        await helper.set(replies: .success(["안녕", "잘 잤어?", "커피 마실래?"]))
        store.nextScene(story.id, description: "다음 날")
        store.suggestReplies(story.id)
        try await settle(store, story.id)
        let opening = await asked()!
        precondition(opening.turn.recap != nil && store.room(story.id)!.messages.last?.recap == opening.turn.recap)
        let asking = try AIAssist.replies(opening.turn, avoiding: []).content()
        precondition(asking.contains("먼저 꺼낼 말"))
        let empty = AIRoom(members: [a.id])
        try store.storeRoom(empty)
        precondition(!store.canSuggest(store.room(empty.id)!))

        // 행동은 앱의 형식으로 합치고, 시계를 움직이는 지문과 부족한 응답은 쓰지 않는다.
        let task = AIAssist.replies(opening.turn, avoiding: [])
        let lines = try task.parse(#"[{"text":"좋아","action":"고개를 끄덕인다."},{"text":"가자","action":"밤"},{"text":" 천천히 ","action":""},{"text":"넷째"}]"#)
        precondition(lines == ["(고개를 끄덕인다.)\n좋아", "가자", "천천히"])
        for bad in [#"[{"text":"하나"},{"text":"하나"},{"text":"둘"}]"#, "추천 없음"] {
            do { _ = try task.parse(bad); fatalError() } catch AIChatFailure.empty {}
        }
        let words = try AIAssist.replies(store.makeTurn(plain), avoiding: []).parse(#"[{"text":"a","action":"x"},{"text":"b"},{"text":"c"}]"#)
        precondition(words == ["a", "b", "c"])
        let reloaded = AIChatStore(directory: base, readKey: { nil })
        precondition(reloaded.ideas.isEmpty)
        print("PASS 내 대답 추천 3개 / 일반·로맨스·온라인·단체 스토리·역할극 / 다시 추천·취소·거절 / 행동 형식과 극중 시계 보호")
    }

    @MainActor
    private static func importedMemories() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let people = AIProfile.examples()
        let p = people[0]
        let answer = AIMessage(author: p.id, name: p.name, text: "알았어")
        var history = [AIMessage(name: "나", text: "지난 장면 기억해", read: true), answer,
                       AIMessage(name: "전환", text: "다음 장면", chapter: .transition),
                       AIMessage(name: "나", text: "내 취미는 별자리 관측이야", read: true), answer,
                       AIMessage(name: "나", text: "내 비밀번호 기억해", read: true), answer,
                       AIMessage(name: "나", text: "사진 기억해", photo: UUID(), read: true), answer]
        for i in 0..<50 {
            history.append(AIMessage(name: "나", text: "다음에 \(i)번 만나자", read: true))
            history.append(AIMessage(author: p.id, name: p.name, text: "응"))
        }
        history.append(AIMessage(name: "나", text: "읽지 않은 내용 기억해"))
        let source = AIRoom(members: people.map(\.id), messages: history, romance: AIRomance())
        let old = AIArchive(profiles: people, rooms: [source])
        try JSONEncoder().encode(old).write(to: base.appending(path: "conversations.json"))
        let store = AIChatStore(directory: base, readKey: { nil })
        precondition(store.memory.items.count == 51 && store.memory.items.allSatisfy { $0.owner == p.id })
        let target = AIRoom(members: [p.id], messages: [AIMessage(name: "나", text: "별자리 관측 어땠어?")])
        let result = store.makeTurn(target).memory.recalls[p.id]!
        precondition(result.facts.count <= 8 && result.facts.contains { $0.text.contains("별자리") })
        store.nextScene(source.id, description: "달라진 시간")
        precondition(store.makeTurn(target).memory.recalls.isEmpty)
        try store.deleteMemory(for: p.id)
        let fresh = AIChatStore(directory: base, readKey: { nil })
        precondition(fresh.memory.items.isEmpty && fresh.room(source.id)!.messages.count > 100)
        print("PASS 기존 기록 이전 / 사진·미응답·이전 장면 제외 / 오래된 주제 회상 / 삭제 후 재생성 방지")
    }
}
