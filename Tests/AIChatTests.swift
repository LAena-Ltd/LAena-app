import Foundation

// macOS에서 실행하는 오프라인 검사. 네트워크와 실제 키체인을 사용하지 않는다.
private actor MockChat {
    var turns: [AITurn] = []
    func reply(_ turn: AITurn) async throws -> AIResponse {
        turns.append(turn)
        if turn.messages.last?.text == "실패" { throw AIChatFailure.quota }
        if turn.messages.last?.text == "취소" { try? await Task.sleep(for: .seconds(3)) }
        return AIResponse(replies: [AIReply(profile: turn.speakers[0], text: "좋아!")])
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
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = MockChat()
        let app = AIChatStore(directory: directory, readKey: { "mock" }, transport: { turn, _ in try await mock.reply(turn) })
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
        precondition(app.send("첫 번째", photo: Data([4, 5]), to: id))
        precondition(app.send("@LUKA, 반가워", photo: nil, to: id))
        precondition(app.typing[id] == "루카" && app.room(id)!.messages[0].read == false)
        try await Task.sleep(for: .milliseconds(1300))
        let first = await mock.turns
        precondition(first.count == 1 && first[0].messages.count == 2)
        let messages = app.room(id)!.messages
        precondition(messages.count == 3 && messages[0].read && messages[1].read && messages[2].author == people[1].id)
        precondition(app.typing[id] == nil && app.room(solo.id)!.messages.isEmpty)
        app.resume(id)
        app.resume(id)
        try await Task.sleep(for: .milliseconds(1200))
        let resumed = await mock.turns
        precondition(resumed.count == 2 && resumed.last!.continuing)
        precondition(app.send("취소", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(620))
        app.stop(id)
        precondition(app.send("실패", photo: nil, to: id))
        try await Task.sleep(for: .milliseconds(700))
        precondition(app.failures[id] != nil && app.typing[id] == nil && app.room(id)!.messages.count == 6)
        let reload = AIChatStore(directory: directory, readKey: { nil })
        precondition(reload.profile(p.id)?.knowledge == "바다" && reload.room(id)?.messages.count == 6)
        precondition(!reload.send("키 없음", photo: nil, to: id) && reload.room(id)?.messages.count == 6)
        let photo = AITurn.file(messages[0].photo!, at: directory)
        precondition(FileManager.default.fileExists(atPath: photo.path))
        reload.removeRoom(id)
        reload.removeRoom(solo.id)
        try reload.removeProfile(p)
        precondition(!FileManager.default.fileExists(atPath: avatar.path) && !FileManager.default.fileExists(atPath: photo.path))
        print("PASS 연속 전송 / 읽음·작성 중 / 수동 이어가기 / 취소·실패 / 재실행·사진 삭제")
    }
}
