import SwiftUI

/// LAena 홈: 주변 기기 한눈에 보기 + 앱 바로가기
struct LAenaHomeView: View {
    @Environment(LAenaRouter.self) private var router
    @EnvironmentObject private var padDeskBrowser: PadDeskHostBrowser
    @Environment(TigerHostBrowser.self) private var tigerBrowser
    @Environment(\.scenePhase) private var scenePhase

    private var devices: [NearbyDevice] {
        NearbyDevice.merge(padDesk: padDeskBrowser.hosts, tiger: tigerBrowser.hosts)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    header
                    devicesSection
                    appsSection
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 32)
                .frame(maxWidth: 1080)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable { rescan() }
        }
        .task {
            padDeskBrowser.start()
            tigerBrowser.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { tigerBrowser.refreshIfNeeded() }
        }
    }

    // MARK: 머리말

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            LAenaWordmark(size: 40)
            Text(greeting)
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        let hello = switch hour {
        case 5..<12: "좋은 아침이에요"
        case 12..<18: "좋은 오후예요"
        case 18..<23: "좋은 저녁이에요"
        default: "늦은 시간이네요"
        }
        let count = devices.count
        return count == 0 ? "\(hello). 내 기기를 찾고 있어요." : "\(hello). 주변에 기기 \(count)대가 있어요."
    }

    // MARK: 주변 기기

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("주변 기기") {
                Button {
                    rescan()
                } label: {
                    Label("다시 찾기", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
            }

            if devices.isEmpty {
                searchingCard
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)], spacing: 16) {
                    ForEach(devices) { device in
                        DeviceCard(device: device)
                    }
                }
            }
        }
    }

    private var searchingCard: some View {
        HStack(alignment: .top, spacing: 16) {
            ProgressView()
                .controlSize(.large)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                Text("같은 네트워크에서 찾는 중…")
                    .font(.headline)
                if let problem = permissionProblem {
                    Text(problem)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else {
                    Text("Mac에서 LAena Host를 켜고 iPad와 같은 Wi‑Fi에 연결하세요. 원격 화면과 사진 공유가 모두 여기에 모입니다.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .laenaCard(padding: 20)
    }

    private var permissionProblem: String? {
        if tigerBrowser.isPermissionDenied {
            return "로컬 네트워크 접근이 꺼져 있습니다. 설정 › 개인정보 보호 및 보안 › 로컬 네트워크에서 LAena를 켜 주세요."
        }
        return padDeskBrowser.problem
    }

    // MARK: 앱

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("앱") { EmptyView() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16)], spacing: 16) {
                ForEach(LAenaModule.all) { module in
                    Button {
                        router.open(module)
                    } label: {
                        ModuleCard(module: module, deviceCount: deviceCount(for: module))
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
        }
    }

    private func deviceCount(for module: LAenaModule) -> Int {
        devices.filter { $0.capabilities.contains(module) }.count
    }

    // MARK: 공통

    private func sectionTitle<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.weight(.bold))
            Spacer()
            trailing()
        }
    }

    private func rescan() {
        tigerBrowser.restart()
        padDeskBrowser.stop()
        padDeskBrowser.start()
    }
}

// MARK: - 기기 카드

private struct DeviceCard: View {
    let device: NearbyDevice
    @Environment(LAenaRouter.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: device.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 50, height: 50)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name)
                        .font(.headline)
                        .lineLimit(1)
                    StatusDot(color: .green, text: device.capabilities.map(\.title).joined(separator: " · "))
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                ForEach(device.capabilities) { module in
                    Button {
                        switch module.tab {
                        case .padDesk: router.openPadDesk(device: device.name)
                        case .tiger: router.openTiger(device: device.name)
                        default: router.open(module)
                        }
                    } label: {
                        Label(module.shortTitle, systemImage: module.symbol)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(module.gradient, in: Capsule())
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
        }
        .laenaCard()
    }
}

// MARK: - 앱 카드

private struct ModuleCard: View {
    let module: LAenaModule
    let deviceCount: Int

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ModuleIcon(module: module, size: 60)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(module.name)
                        .font(.title3.weight(.bold))
                    Text(module.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(module.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                StatusDot(color: deviceCount > 0 ? .green : Color(.tertiaryLabel),
                          text: deviceCount > 0 ? "연결할 수 있는 기기 \(deviceCount)대" : "찾은 기기 없음")
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .foregroundStyle(.primary)
        .laenaCard()
        .contentShape(RoundedRectangle(cornerRadius: LAenaTheme.cardCorner, style: .continuous))
    }
}

/// 누르면 살짝 작아지는 버튼
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}
