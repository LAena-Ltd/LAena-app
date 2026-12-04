import SwiftUI

/// 친구 탭: 온라인 / 전체 / 대기 중 / 차단
struct DAFriendsView: View {
    @Environment(DiscordAltClient.self) private var client
    let openChannel: (DAChannel) -> Void

    enum Filter: String, CaseIterable, Identifiable {
        case online = "온라인", all = "전체", pending = "대기 중", blocked = "차단"
        var id: Self { self }
    }

    @State private var filter: Filter = .online
    @State private var search = ""
    @State private var profileUser: DAUser?
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                ForEach(rows) { rel in
                    if let user = rel.user {
                        row(rel, user: user)
                    }
                }
            } header: {
                Text("\(filter.rawValue) — \(rows.count)명")
            }
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(emptyText, systemImage: "person.2")
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("보기", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .searchable(text: $search, prompt: "친구 검색")
        .navigationTitle("친구")
        .sheet(item: $profileUser) { user in
            DAProfileView(user: user, openChannel: openChannel)
        }
        .alert("오류", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private var emptyText: String {
        switch filter {
        case .online: "온라인인 친구가 없습니다"
        case .all: "친구가 없습니다"
        case .pending: "대기 중인 요청이 없습니다"
        case .blocked: "차단한 사람이 없습니다"
        }
    }

    private var rows: [DARelationship] {
        let filtered = client.relationships.filter { rel in
            switch filter {
            case .online: rel.type == 1 && client.onlineStatus(of: rel.id) != "offline"
            case .all: rel.type == 1
            case .pending: rel.type == 3 || rel.type == 4
            case .blocked: rel.type == 2
            }
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return filtered
            .filter { q.isEmpty || ($0.user?.displayName.lowercased().contains(q) ?? false) || ($0.user?.username.lowercased().contains(q) ?? false) }
            .sorted { ($0.user?.displayName.lowercased() ?? "") < ($1.user?.displayName.lowercased() ?? "") }
    }

    @ViewBuilder
    private func row(_ rel: DARelationship, user: DAUser) -> some View {
        HStack(spacing: 12) {
            Button { profileUser = user } label: {
                HStack(spacing: 12) {
                    DAAvatar(user: user, size: 40, status: rel.type == 1 ? client.onlineStatus(of: user.id) : nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rel.nickname ?? user.displayName).font(.body.weight(.medium)).lineLimit(1)
                        Text(subtitle(rel, user: user)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            switch rel.type {
            case 1:
                Button {
                    Task {
                        do { openChannel(try await client.openDM(with: user.id)) } catch { problem = error.localizedDescription }
                    }
                } label: {
                    Image(systemName: "bubble.left.fill")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("메시지 보내기")
            case 3:
                Button { act { try await client.acceptFriend(user.id) } } label: { Image(systemName: "checkmark") }
                    .buttonStyle(.bordered).tint(.green).accessibilityLabel("수락")
                Button { act { try await client.removeRelationship(user.id) } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.bordered).tint(.red).accessibilityLabel("거절")
            case 4:
                Button { act { try await client.removeRelationship(user.id) } } label: { Image(systemName: "xmark") }
                    .buttonStyle(.bordered).accessibilityLabel("요청 취소")
            case 2:
                Button("차단 해제") { act { try await client.removeRelationship(user.id) } }
                    .buttonStyle(.bordered)
            default:
                EmptyView()
            }
        }
    }

    private func subtitle(_ rel: DARelationship, user: DAUser) -> String {
        switch rel.type {
        case 3: return "받은 친구 요청"
        case 4: return "보낸 친구 요청"
        case 2: return user.username
        default:
            let status = client.onlineStatus(of: user.id)
            return client.activity(of: user.id) ?? DAStyle.statusText(status)
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
