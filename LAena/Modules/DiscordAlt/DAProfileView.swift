import SwiftUI

/// 사용자 프로필 (배너·자기소개·함께 있는 서버)
struct DAProfileView: View {
    @Environment(DiscordAltClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let user: DAUser
    var openChannel: ((DAChannel) -> Void)? = nil

    @State private var profile: DAProfile?
    @State private var problem: String?

    private var shownUser: DAUser { profile?.user ?? user }

    private var bannerURL: URL? {
        if let hash = profile?.userProfile?.banner ?? profile?.user.banner {
            return DACDN.url("banners/\(user.id)", hash: hash, size: 600)
        }
        return nil
    }

    private var accent: Color {
        (profile?.userProfile?.accentColor ?? profile?.user.accentColor).map { Color(rgb: $0) } ?? DAStyle.accent.opacity(0.6)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        Group {
                            if let bannerURL {
                                DARemoteImage(url: bannerURL) { accent }
                            } else {
                                accent
                            }
                        }
                        .frame(height: 150)
                        .frame(maxWidth: .infinity)
                        .clipped()

                        DAAvatar(user: shownUser, size: 92, status: client.onlineStatus(of: user.id))
                            .padding(5)
                            .background(Circle().fill(Color(.systemBackground)))
                            .offset(x: 16, y: 48)
                    }
                    .padding(.bottom, 56)

                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shownUser.displayName).font(.title2.weight(.bold))
                            HStack(spacing: 6) {
                                Text(shownUser.username)
                                if let pronouns = profile?.userProfile?.pronouns, !pronouns.isEmpty {
                                    Text("· \(pronouns)")
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        }

                        if let act = client.activity(of: user.id) {
                            Label(act, systemImage: "gamecontroller")
                                .font(.subheadline)
                        }

                        if let bio = profile?.userProfile?.bio, !bio.isEmpty {
                            section("자기소개") {
                                Text(DAMarkup.plain(bio)).font(.subheadline)
                            }
                        }

                        if let mutual = profile?.mutualGuilds, !mutual.isEmpty {
                            section("함께 있는 서버 \(mutual.count)개") {
                                ForEach(mutual, id: \.id) { m in
                                    if let g = client.guild(m.id) {
                                        HStack(spacing: 10) {
                                            DAGuildIcon(guild: g, size: 28)
                                            Text(g.displayName).font(.subheadline)
                                            if let nick = m.nick {
                                                Text("(\(nick))").font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if let problem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }

                        if let openChannel, user.id != client.me?.id {
                            Button {
                                Task {
                                    do {
                                        let ch = try await client.openDM(with: user.id)
                                        dismiss()
                                        openChannel(ch)
                                    } catch {
                                        problem = error.localizedDescription
                                    }
                                }
                            } label: {
                                Label("메시지 보내기", systemImage: "bubble.left.fill")
                                    .frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(DAStyle.accent)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                }
            }
            .ignoresSafeArea(edges: .top)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("닫기") { dismiss() }
                }
            }
            .task {
                do { profile = try await client.profile(user.id) } catch { problem = error.localizedDescription }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
