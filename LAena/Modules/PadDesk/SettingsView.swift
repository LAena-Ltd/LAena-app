import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = ClientSettings.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("화면 모드", selection: $settings.stream.displayMode) {
                        ForEach(DisplayMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Picker("Mac 화면 크기", selection: $settings.stream.desktopScale) {
                        ForEach(ClientSettings.desktopScaleOptions.indices, id: \.self) { index in
                            let option = ClientSettings.desktopScaleOptions[index]
                            Text(option.1).tag(option.0)
                        }
                    }
                    .disabled(settings.stream.displayMode == .mainDisplay)
                } header: {
                    Text("화면 맞춤")
                } footer: {
                    Text(modeDescription)
                }

                Section {
                    Picker("최대 비트레이트", selection: $settings.stream.maxBitrateMbps) {
                        ForEach(ClientSettings.bitrateOptions, id: \.self) { mbps in
                            Text("\(mbps) Mbps").tag(mbps)
                        }
                    }
                    Picker("스트림 해상도", selection: $settings.stream.resolutionScale) {
                        ForEach(ClientSettings.resolutionOptions.indices, id: \.self) { index in
                            let option = ClientSettings.resolutionOptions[index]
                            Text(option.1).tag(option.0)
                        }
                    }
                    Picker("프레임레이트", selection: $settings.stream.frameRate) {
                        ForEach(ClientSettings.frameRateOptions, id: \.self) { fps in
                            Text("\(fps) fps").tag(fps)
                        }
                    }
                    Picker("코덱", selection: $settings.stream.codec) {
                        ForEach(VideoCodec.allCases) { codec in
                            Text(codec.title).tag(codec)
                        }
                    }
                    Toggle("밖에서 접속하면 화질 자동 조정", isOn: $settings.autoRemoteQuality)
                } header: {
                    Text("화질과 지연")
                } footer: {
                    Text("비트레이트는 네트워크가 밀리면 자동으로 낮아졌다가 회복됩니다. Tailscale·LTE로 밖에서 접속하면 최대 12Mbps·해상도 75%로 자동 조정됩니다(끌 수 있음). 120fps는 ProMotion iPad와 성능 좋은 Mac에서만 권장합니다.")
                }

                Section {
                    Picker("기본 입력 방식", selection: $settings.pointerMode) {
                        ForEach(PointerMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("트랙패드 속도: \(String(format: "%.1f", settings.trackpadSpeed))")
                        Slider(value: $settings.trackpadSpeed, in: 0.5...4.0, step: 0.1)
                    }
                    Toggle("스크롤 방향 반대로", isOn: $settings.invertScroll)
                    Toggle("커서를 iPad에서 그리기 (커서 지연 없음)", isOn: $settings.stream.localCursor)
                } header: {
                    Text("마우스·터치")
                }

                Section {
                    Picker("한/영 전환 키", selection: $settings.inputSourceKey) {
                        ForEach(InputSourceKey.allCases) { key in
                            Text(key.title).tag(key)
                        }
                    }
                } header: {
                    Text("키보드")
                } footer: {
                    Text("선택한 키를 누르면 Mac의 입력 소스(ABC ↔ 한국어)가 바뀝니다. 한국어 키보드의 한/영 키는 항상 동작합니다. Caps Lock을 쓰려면 iPad 설정 > 일반 > 키보드 > 하드웨어 키보드에서 'Caps Lock으로 언어 전환'을 끄세요.")
                }

                Section {
                    Toggle("Mac 소리를 iPad로 듣기", isOn: $settings.stream.audioEnabled)
                } header: {
                    Text("소리")
                } footer: {
                    Text("Mac에서 나는 소리를 iPad 스피커(또는 이어폰)로 재생합니다. 약 1.5Mbps를 씁니다.")
                }

                Section {
                    Toggle("연결 정보 표시 (지연·fps·Mbps)", isOn: $settings.showStats)
                }
            }
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") { dismiss() }
                }
            }
        }
    }

    private var modeDescription: String {
        switch settings.stream.displayMode {
        case .dedicated:
            return "iPad 해상도·비율과 똑같은 가상 디스플레이를 만들고 Mac 본체 화면이 이를 미러링합니다. 데스크톱 전체가 iPad에 꽉 차게 맞춰집니다 (연결을 끊으면 원래대로)."
        case .extended:
            return "iPad 비율의 보조 모니터를 추가합니다. Mac 화면은 그대로 두고 iPad를 두 번째 화면으로 씁니다."
        case .mainDisplay:
            return "Mac 화면을 그대로 보여줍니다. 비율이 다르면 위아래 또는 좌우에 여백이 생깁니다."
        }
    }
}
