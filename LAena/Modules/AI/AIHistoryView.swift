import SwiftUI

struct AIHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [AIHistoryEntry]
    let jump: (UUID) -> Void
    @State private var filter: AIHistoryEntry.Category?
    @State private var query = ""

    private var results: [AIHistoryEntry] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.compactMap { $0.filtered(by: filter, query: keyword) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("변화 종류", selection: $filter) {
                    Text("전체").tag(nil as AIHistoryEntry.Category?)
                    ForEach(AIHistoryEntry.Category.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(Optional(kind))
                    }
                }.pickerStyle(.segmented).padding(.horizontal, 18).padding(.vertical, 12)
                Divider()
                let matches = results
                if matches.isEmpty {
                    ContentUnavailableView(entries.isEmpty ? "아직 변화가 없어요" : "일치하는 기록이 없어요",
                                           systemImage: "clock.arrow.circlepath",
                                           description: Text(entries.isEmpty
                                                ? "장면이나 관계가 바뀌면 이곳에 순서대로 남아요."
                                                : "다른 분류나 검색어로 찾아보세요."))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { entry in
                                AIHistoryRow(entry: entry) { id in
                                    jump(id)
                                    dismiss()
                                }
                            }
                        }.padding(.horizontal, 20).padding(.vertical, 12)
                    }
                }
            }
            .background(AIChatStyle.canvas)
            .navigationTitle("변화 기록")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "인물, 장소, 대사 검색")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } }
            }
        }
    }
}

private struct AIHistoryRow: View {
    let entry: AIHistoryEntry
    let jump: (UUID) -> Void

    private var context: String {
        [entry.time, entry.place].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.headline)
                    if !context.isEmpty {
                        Text(context).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let id = entry.messageID {
                    Button { jump(id) } label: {
                        Label("대화 보기", systemImage: "arrow.turn.down.right")
                            .font(.footnote.weight(.medium))
                    }.tint(AIChatStyle.accent).buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            if !entry.quote.isEmpty {
                Text(verbatim: entry.quote).font(.subheadline).lineLimit(3).foregroundStyle(.secondary)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Capsule().fill(AIChatStyle.accent.opacity(0.55)).frame(width: 3)
                    }
            }
            VStack(alignment: .leading, spacing: 11) {
                ForEach(Array(entry.changes.enumerated()), id: \.offset) { index, change in
                    if index > 0 { Divider() }
                    changeRow(change)
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(AIChatStyle.sidebar, in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.vertical, 13)
    }

    private func changeRow(_ change: AIHistoryEntry.Change) -> some View {
        let scene = change.category == .scene
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(change.label, systemImage: scene ? "theatermasks" : "heart")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(scene ? AIChatStyle.accent : AIChatStyle.author)
                Spacer()
                if let delta = change.delta {
                    Text(String(format: "%+d", delta)).monospacedDigit().font(.footnote.bold())
                        .foregroundStyle(delta > 0 ? AIChatStyle.author : Color.orange)
                }
            }
            if !change.before.isEmpty || !change.after.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if !change.before.isEmpty {
                        Text(verbatim: change.before).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: change.after.isEmpty ? "미정" : change.after).fontWeight(.medium)
                }
            }
            if !change.detail.isEmpty {
                Text(verbatim: change.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
