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
                VStack(alignment: .leading, spacing: 44) {
                    header
                    devicesSection
                    appsSection
                }
                .padding(.horizontal, LAenaTheme.pagePadding)
                .padding(.top, 20)
                .padding(.bottom, 40)
                .frame(maxWidth: 1040)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemBackground))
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
        VStack(alignment: .leading, spacing: 28) {
            LAenaLockup(height: 30)
            VStack(alignment: .leading, spacing: 6) {
                Text(greeting)
                    .font(.largeTitle.weight(.bold))
                Text(summary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "좋은 아침이에요"
        case 12..<18: "좋은 오후예요"
        case 18..<23: "좋은 저녁이에요"
        default: "늦은 시간이네요"
        }
    }

    private var summary: String {
        devices.isEmpty ? "내 기기를 찾고 있어요." : "주변에 기기 \(devices.count)대가 있어요."
    }

    // MARK: 주변 기기

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("주변 기기") {
                Button {
                    rescan()
                } label: {
                    Label("다시 찾기", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .laenaGlassButton()
                .tint(.primary)
                .accessibilityLabel("다시 찾기")
            }

            if devices.isEmpty {
                searchingCard
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 18, alignment: .top)], spacing: 18) {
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
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text("같은 네트워크에서 찾는 중")
                    .font(.headline)
                if let problem = permissionProblem {
                    Text(problem)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else {
                    Text("Mac에서 LAena Host를 켜고 iPad와 같은 Wi‑Fi에 연결하세요.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .laenaCard(padding: 22)
    }

    private var permissionProblem: String? {
        if tigerBrowser.isPermissionDenied {
            return "로컬 네트워크 접근이 꺼져 있습니다. 설정 › 개인정보 보호 및 보안 › 로컬 네트워크에서 LAena를 켜 주세요."
        }
        return padDeskBrowser.problem
    }

    // MARK: 앱

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("앱") { EmptyView() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 18, alignment: .top)], spacing: 18) {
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
        HStack(alignment: .center) {
            Text(title)
                .font(.title2.weight(.semibold))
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
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Image(systemName: device.symbol)
                    .font(.system(size: 26, weight: .light))
                    .frame(width: 40)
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
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 30)
                    }
                    .laenaGlassButton(prominent: true)
                    .tint(module.color)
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
            ModuleIcon(module: module, size: 56)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(module.name)
                        .font(.title3.weight(.semibold))
                    Text(module.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(module.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if module.needsDevice {
                    StatusDot(color: deviceCount > 0 ? .green : Color(.tertiaryLabel),
                              text: deviceCount > 0 ? "연결할 수 있는 기기 \(deviceCount)대" : "찾은 기기 없음")
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 6)
        }
        .foregroundStyle(.primary)
        .laenaCard()
        .contentShape(RoundedRectangle(cornerRadius: LAenaTheme.cardCorner, style: .continuous))
    }
}
