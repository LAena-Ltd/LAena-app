import SwiftUI

/// 메시지 본문: 멘션·채널·마크다운을 적용하고 커스텀 이모지는 그림으로 넣음.
/// 이모지만 있는 메시지는 크게 보여 줌 (공식 앱과 같음)
struct DAMessageText: View {
    @Environment(DiscordAltClient.self) private var client
    let text: String
    let message: DAMessage

    private var emojiImages: DAEmojiImages { DAEmojiImages.shared }

    var body: some View {
        let segments = DAMarkup.segments(text)
        if let jumbo = DAMarkup.jumboEmojis(segments) {
            HStack(spacing: 4) {
                ForEach(Array(jumbo.enumerated()), id: \.offset) { _, e in
                    DAEmojiView(emoji: e, size: 44)
                }
            }
        } else {
            (DAMarkup.text(segments, message: message, client: client, emojiImages: emojiImages)
             + (message.editedTimestamp != nil
                ? Text(" (수정됨)").font(.caption2).foregroundStyle(.tertiary)
                : Text("")))
                .font(.body)
                .textSelection(.enabled)
        }
    }
}

@MainActor
enum DAMarkup {
    enum Segment {
        case text(String)
        case emoji(DAEmoji)
    }

    /// 커스텀 이모지 <:이름:id> / <a:이름:id> 기준으로 나눔
    nonisolated static func segments(_ text: String) -> [Segment] {
        guard let regex = try? NSRegularExpression(pattern: #"<(a?):(\w+):(\d+)>"#) else { return [.text(text)] }
        let ns = text as NSString
        var result: [Segment] = []
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last {
                result.append(.text(ns.substring(with: NSRange(location: last, length: m.range.location - last))))
            }
            result.append(.emoji(DAEmoji(id: ns.substring(with: m.range(at: 3)),
                                         name: ns.substring(with: m.range(at: 2)),
                                         animated: m.range(at: 1).length > 0)))
            last = m.range.location + m.range.length
        }
        if last < ns.length { result.append(.text(ns.substring(from: last))) }
        return result
    }

    /// 이모지만 있으면(최대 27개) 크게 보여 줄 목록
    static func jumboEmojis(_ segments: [Segment]) -> [DAEmoji]? {
        var list: [DAEmoji] = []
        for seg in segments {
            switch seg {
            case .emoji(let e): list.append(e)
            case .text(let t):
                for ch in t where !ch.isWhitespace {
                    guard ch.isEmoji else { return nil }
                    list.append(DAEmoji(name: String(ch)))
                }
            }
        }
        return (1...27).contains(list.count) ? list : nil
    }

    static func text(_ segments: [Segment], message: DAMessage, client: DiscordAltClient, emojiImages: DAEmojiImages) -> Text {
        var result = Text("")
        for seg in segments {
            switch seg {
            case .text(let t):
                result = result + Text(render(t, message: message, client: client))
            case .emoji(let e):
                if let img = emojiImages.image(for: e, pointSize: 20) {
                    result = result + Text(Image(uiImage: img)).baselineOffset(-4)
                } else {
                    result = result + Text(":\(e.name ?? ""):").foregroundStyle(.secondary)
                }
            }
        }
        return result
    }

    static func render(_ text: String, message: DAMessage, client: DiscordAltClient) -> AttributedString {
        var s = text
        // <@id>, <@!id> → @이름
        s = replace(#"<@!?(\d+)>"#, in: s) { id in
            let user = message.mentions?.first { $0.id == id } ?? client.users[id]
            return "**@\(user?.displayName ?? "알 수 없음")**"
        }
        // <#id> → #채널
        s = replace(#"<#(\d+)>"#, in: s) { id in "**#\(client.channel(id)?.name ?? "알 수 없음")**" }
        // <@&id> → @역할
        s = replace(#"<@&(\d+)>"#, in: s) { _ in "**@역할**" }
        s = plain(s)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(text)
    }

    /// 커스텀 이모지 <:이름:id> / <a:이름:id> → :이름:, 타임스탬프 <t:초:형식> → 날짜
    nonisolated static func plain(_ text: String) -> String {
        var s = replace(#"<a?:(\w+):\d+>"#, in: text) { ":\($0):" }
        s = replace(#"<t:(-?\d+)(?::\w)?>"#, in: s) { sec in
            guard let v = Double(sec) else { return sec }
            return Date(timeIntervalSince1970: v).formatted(date: .abbreviated, time: .shortened)
        }
        return s
    }

    /// 첫 번째 캡처 그룹을 받아 바꿀 글자를 돌려줌
    nonisolated private static func replace(_ pattern: String, in text: String, with transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            result += transform(ns.substring(with: m.range(at: 1)))
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}

private extension Character {
    /// 그림 문자 이모지인지 (숫자·# 같은 글자는 제외)
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        return first.properties.isEmoji && (unicodeScalars.count > 1 || first.value > 0x238C)
    }
}
