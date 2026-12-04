import SwiftUI

/// 반응으로 달 이모지 고르기: 자주 쓰는 이모지 + 내가 있는 서버의 커스텀 이모지
struct DAEmojiPicker: View {
    @Environment(DiscordAltClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let onPick: (DAEmoji) -> Void

    @State private var search = ""

    private static let common: [String] = [
        "👍", "👎", "❤️", "🔥", "😂", "🤣", "😭", "😢", "😮", "😱", "😡", "🥺",
        "🙏", "👏", "🎉", "💯", "✅", "❌", "👀", "🤔", "😎", "🥰", "😍", "😘",
        "😅", "😆", "🙂", "🙃", "😴", "🤯", "🤡", "💀", "👻", "💩", "🤝", "✨",
        "⭐", "💖", "💔", "💜", "💙", "💚", "💛", "🧡", "🖤", "🤍", "🫶", "🫠",
        "🐶", "🐱", "🐯", "🦅", "🍕", "🍺", "☕", "🎮", "🎵", "📌", "⚠️", "❓",
    ]

    private let columns = [GridItem(.adaptive(minimum: 44), spacing: 6)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if search.isEmpty {
                        section("자주 쓰는 이모지") {
                            ForEach(Self.common, id: \.self) { e in
                                cell(DAEmoji(name: e))
                            }
                        }
                    }
                    ForEach(client.customEmojiGroups, id: \.guild.id) { group in
                        let emojis = filtered(group.emojis)
                        if !emojis.isEmpty {
                            section(group.guild.displayName, guild: group.guild) {
                                ForEach(emojis, id: \.key) { e in cell(e) }
                            }
                        }
                    }
                }
                .padding()
            }
            .searchable(text: $search, prompt: "서버 이모지 이름 검색")
            .navigationTitle("반응 추가")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func filtered(_ emojis: [DAEmoji]) -> [DAEmoji] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? emojis : emojis.filter { ($0.name ?? "").lowercased().contains(q) }
    }

    private func section<Content: View>(_ title: String, guild: DAGuild? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let guild { DAGuildIcon(guild: guild, size: 18) }
                Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 6) { content() }
        }
    }

    private func cell(_ emoji: DAEmoji) -> some View {
        Button {
            onPick(emoji)
            dismiss()
        } label: {
            DAEmojiView(emoji: emoji, size: 30)
                .frame(width: 44, height: 44)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(emoji.name ?? "이모지")
    }
}
