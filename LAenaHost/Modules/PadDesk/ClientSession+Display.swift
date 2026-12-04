import Foundation
import CoreGraphics
import os

/// 디스플레이 모드(가상 디스플레이/미러링/기본 화면)와 캡처 크기 재구성
extension ClientSession {
    /// queue에서 호출. 요청이 몰리면 마지막 요청만 반영된다.
    func scheduleReconfigure() {
        let request = ReconfigureRequest(settings: settings, pixelSize: clientPixelSize)
        Task { @MainActor in
            await self.runReconfigure(request)
        }
    }

    @MainActor
    private func runReconfigure(_ request: ReconfigureRequest) async {
        if reconfiguring {
            pendingRequest = request
            return
        }
        reconfiguring = true
        var next: ReconfigureRequest? = request
        while let current = next {
            await performReconfigure(current)
            next = pendingRequest
            pendingRequest = nil
        }
        reconfiguring = false
    }

    @MainActor
    private func performReconfigure(_ request: ReconfigureRequest) async {
        guard !ended else { return }
        let s = request.settings
        let pixelW = max(320, Int(request.pixelSize.width))
        let pixelH = max(240, Int(request.pixelSize.height))
        var mode = s.displayMode
        var notice: String?
        var displayID = CGMainDisplayID()

        if mode == .mainDisplay {
            virtualDisplay.teardown()
            displayID = CGMainDisplayID()
        } else {
            // iPad 픽셀 ÷ 배율 = Mac에서 보이는 화면 크기(포인트). 비율은 iPad와 완전히 동일
            let scale = min(max(s.desktopScale, 1.0), 3.0)
            let config = VirtualDisplayManager.Configuration(
                pointsWidth: Self.even(Double(pixelW) / scale),
                pointsHeight: Self.even(Double(pixelH) / scale),
                hiDPI: scale > 1.01,
                refreshRate: Double(min(max(s.frameRate, 30), 120)))
            do {
                let wasMirroring = virtualDisplay.isMirroring
                let id = try await virtualDisplay.apply(config)
                virtualDisplay.setMirroring(mode == .dedicated)
                displayID = id
                if mode == .dedicated && !wasMirroring {
                    // 미러링 전환은 화면이 한 번 깜빡이며 잠시 걸림
                    try? await Task.sleep(nanoseconds: 900_000_000)
                }
            } catch {
                log.error("virtual display failed: \(error.localizedDescription)")
                notice = "가상 디스플레이를 만들지 못해 현재 Mac 화면을 그대로 보여줍니다."
                mode = .mainDisplay
                virtualDisplay.teardown()
                displayID = CGMainDisplayID()
            }
        }
        guard !ended else { return }

        // 스트림 크기: 디스플레이 비율 유지 + iPad 픽셀 안에 맞춤
        let bounds = CGDisplayBounds(displayID)
        let resolution = min(max(s.resolutionScale, 0.25), 1.0)
        let fit = min(Double(pixelW) * resolution / Double(bounds.width),
                      Double(pixelH) * resolution / Double(bounds.height))
        let streamW = Self.even(Double(bounds.width) * fit)
        let streamH = Self.even(Double(bounds.height) * fit)

        let config = ScreenStreamer.Config(displayID: displayID, width: streamW, height: streamH,
                                           frameRate: s.frameRate, showsCursor: !s.localCursor,
                                           captureAudio: s.audioEnabled)
        let changed: Bool
        do {
            changed = try await streamer.update(config)
        } catch {
            _ = CGRequestScreenCaptureAccess()   // 권한 창을 다시 띄움
            let message = "화면 캡처를 시작할 수 없습니다. Mac의 시스템 설정 > 개인정보 보호 및 보안 > "
                + "화면 및 시스템 오디오 기록에서 PadDesk Host를 허용한 뒤 앱을 다시 실행하세요.\n(\(error.localizedDescription))"
            queue.async { self.sendError(message) }
            return
        }

        let info = HostHello(protocolVersion: PadDeskProtocol.version,
                             hostName: HostInfo.computerName,
                             displayMode: mode,
                             displayWidthPoints: Double(bounds.width),
                             displayHeightPoints: Double(bounds.height),
                             notice: notice,
                             screenRecordingGranted: Permissions.screenRecording,
                             accessibilityGranted: Permissions.accessibility)
        let finalMode = mode
        queue.async {
            self.activeDisplayID = displayID
            self.activeMode = finalMode
            self.injector.displayBounds = bounds
            self.streamSize = (streamW, streamH)
            if changed { self.didReconfigure() }
            let first = !self.started
            self.started = true
            self.connection.send(first ? .helloAck(info) : .displayInfo(info))
            if !changed { self.requestKeyframe() }
        }
        if s.localCursor { cursorMonitor.resend() }
    }

    static func even(_ value: Double) -> Int {
        max(2, Int(value.rounded()) & ~1)
    }
}
