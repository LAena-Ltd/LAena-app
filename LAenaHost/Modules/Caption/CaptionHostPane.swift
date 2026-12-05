import SwiftUI

/// 창의 '이미지 분석' 화면: 모델 상태 · 자동 종료 · 파일 위치 · 기록
struct CaptionHostPane: View {
    @Environment(CaptionHostController.self) private var caption

    var body: some View {
        @Bindable var caption = caption

        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 24)
                .padding(.bottom, 8)

            Form {
                Section {
                    LabeledContent("상태") {
                        HostStatusLine(color: caption.summaryColor, text: caption.summaryText)
                    }
                    if let unloadAt = caption.unloadAt, caption.phase == .ready {
                        LabeledContent("자동으로 끔") {
                            Text(unloadAt, style: .relative)
                                .monospacedDigit()
                        }
                    }
                    HStack {
                        Text("켜져 있는 동안 메모리 약 7.5GB를 씁니다. 요청이 오면 켜지고(약 12초), 쉬면 꺼집니다.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("지금 끄기") { caption.unloadNow() }
                            .disabled(caption.phase == .unloaded)
                    }
                } header: {
                    Text("모델 · \(CaptionEngine.modelName)")
                }

                Section("메모리 아끼기") {
                    Picker("쉬면 끄기", selection: $caption.idleTimeout) {
                        ForEach(CaptionHostController.idleChoices, id: \.self) { seconds in
                            Text(Self.durationText(seconds)).tag(seconds)
                        }
                    }
                    .onChange(of: caption.idleTimeout) { caption.applySettings() }
                    Toggle("원격 화면(PadDesk) 연결 중에는 쉬기", isOn: $caption.pauseDuringRemote)
                        .onChange(of: caption.pauseDuringRemote) { caption.applySettings() }
                    Text("원격 화면이 연결되면 켜져 있던 모델도 바로 끕니다. 메모리 압력이 노랑 이상이면 모델을 켜지 않습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                PersonaSettingsSections()

                Section {
                    fileRow("모델", path: caption.modelPath) {
                        caption.choose(\.modelPath, message: "조이캡션 GGUF 파일을 고르세요.")
                    }
                    fileRow("이미지 인코더 (mmproj)", path: caption.projectorPath) {
                        caption.choose(\.projectorPath, message: "mmproj GGUF 파일을 고르세요.")
                    }
                    fileRow("llama-server", path: caption.serverBinary) {
                        caption.choose(\.serverBinary, message: "llama-server 실행 파일을 고르세요.")
                    }
                    Button("모델 로그 보기") { caption.revealLog() }
                        .buttonStyle(.link)
                } header: {
                    Text("파일")
                } footer: {
                    if !caption.missingFiles.isEmpty {
                        Text("파일을 찾을 수 없습니다. 외장 SSD(outssd)가 연결돼 있는지 확인하세요.")
                            .foregroundStyle(.orange)
                    }
                }

                Section("기록") {
                    LabeledContent("분석한 이미지", value: "\(caption.jobCount)장")
                    LabeledContent("저장된 결과로 바로 답함", value: "\(caption.cacheHits)번")
                    LabeledContent("저장된 결과") {
                        HStack {
                            Text("\(caption.savedCount)개").monospacedDigit()
                            Button("모두 지우기") { caption.clearSaved() }
                                .controlSize(.small)
                                .disabled(caption.savedCount == 0)
                        }
                    }
                    if let result = caption.lastResult {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("마지막 결과 · \(result.mode.title) · \(String(format: "%.1f", result.seconds))초\(result.cached ? " (저장됨)" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(result.text)
                                .font(.callout)
                                .textSelection(.enabled)
                                .lineLimit(6)
                        }
                    }
                    if let client = caption.lastClient, let date = caption.lastActivity {
                        LabeledContent("마지막 요청") {
                            Text("\(client) · \(date.formatted(.relative(presentation: .named)))")
                        }
                    }
                }

                Section("연결") {
                    LabeledContent("주소") {
                        Text(addressText)
                            .textSelection(.enabled)
                            .monospacedDigit()
                    }
                    Text("같은 Wi‑Fi나 Tailscale의 iPad에서 이미지 URL을 보내면 이 Mac이 직접 받아서 영어 설명을 돌려줍니다. 허용된 이미지 사이트만 받습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { caption.refreshAddresses() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            HostModuleBadge(module: .caption, size: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text("이미지 분석 · Caption")
                    .font(.title2.weight(.semibold))
                HostStatusLine(color: caption.summaryColor, text: caption.summaryText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Toggle("이미지 분석", isOn: Binding(
                get: { caption.isEnabled },
                set: { caption.setEnabled($0) }
            ))
            .toggleStyle(.switch)
            .tint(HostModule.caption.color)
            .labelsHidden()
            .controlSize(.large)
        }
    }

    private func fileRow(_ title: String, path: String, choose: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: FileManager.default.fileExists(atPath: path) ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(FileManager.default.fileExists(atPath: path) ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("변경…", action: choose)
        }
    }

    private var addressText: String {
        guard case let .running(port) = caption.listener else { return "—" }
        let ips = caption.addresses.isEmpty ? ["알 수 없음"] : caption.addresses
        return ips.map { "\($0):\(port)" }.joined(separator: "\n")
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(Int(seconds))초 뒤" : "\(Int(seconds / 60))분 뒤"
    }
}
