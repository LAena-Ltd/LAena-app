import UIKit

// MARK: - 키보드

extension RemoteSessionViewController: KeyboardCaptureDelegate {
    func setupKeyboard() {
        keyboardView.delegate = self
        keyboardView.accessoryBar = accessoryBar
        accessoryBar.onKey = { [weak self] code in self?.tapKey(code) }
        accessoryBar.onHide = { [weak self] in
            self?.keyboardView.softwareKeyboardVisible = false
            self?.accessoryBar.clearModifiers()
        }
    }

    /// 하드웨어 키: 누르는 즉시 Mac으로 (텍스트 시스템을 거치지 않음)
    func keyboardCapture(hidUsage: Int, down: Bool) {
        guard isConnected else { return }
        // 한국어 키보드의 한/영 키
        if hidUsage == KeyMapping.hidLang1 {
            if down { connection.send(.inputSourceToggle) }
            return
        }
        let isToggleKey: Bool
        switch settings.inputSourceKey {
        case .capsLock: isToggleKey = hidUsage == KeyMapping.hidCapsLock
        case .rightCommand: isToggleKey = hidUsage == KeyMapping.hidRightGUI
        case .rightOption: isToggleKey = hidUsage == KeyMapping.hidRightAlt
        case .none: isToggleKey = false
        }
        if isToggleKey {
            if down { connection.send(.inputSourceToggle) }
            return
        }
        guard let code = KeyMapping.macKeyCode(forHIDUsage: hidUsage) else { return }
        connection.send(.key(code: code, down: down))
    }

    /// 화면 키보드: 완성된 글자를 그대로 전송
    func keyboardCapture(insertText text: String) {
        guard isConnected else { return }
        let sticky = accessoryBar.stickyModifiers
        if !sticky.isEmpty, text.count == 1, let ch = text.first, let stroke = KeyMapping.keyStroke(for: ch) {
            var modifiers = Array(sticky)
            if stroke.shift && !sticky.contains(MacKey.shift) { modifiers.append(MacKey.shift) }
            combo(stroke.code, modifiers)
            accessoryBar.clearModifiers()
            return
        }
        if text == "\n" {
            tapKey(MacKey.returnKey)
            return
        }
        connection.send(.text(text))
    }

    func keyboardCaptureDeleteBackward() {
        guard isConnected else { return }
        tapKey(MacKey.delete)
    }

    /// 보조 키 막대의 고정 수정키와 함께 키 한 번 누르기
    func tapKey(_ code: UInt16) {
        let sticky = Array(accessoryBar.stickyModifiers)
        combo(code, sticky)
        if !sticky.isEmpty { accessoryBar.clearModifiers() }
    }

    func combo(_ code: UInt16, _ modifiers: [UInt16]) {
        guard isConnected else { return }
        for m in modifiers { connection.send(.key(code: m, down: true)) }
        connection.send(.key(code: code, down: true))
        connection.send(.key(code: code, down: false))
        for m in modifiers.reversed() { connection.send(.key(code: m, down: false)) }
    }

    func toggleSoftwareKeyboard() {
        keyboardView.softwareKeyboardVisible.toggle()
        keyboardView.becomeFirstResponder()
    }
}

// MARK: - 툴바 / 빠른 설정

extension RemoteSessionViewController {
    func setupToolbar() {
        toolbar.setItems([
            .init(id: "keyboard", symbol: "keyboard", action: { [weak self] in self?.toggleSoftwareKeyboard() }),
            .init(id: "mode", symbol: modeSymbol, action: { [weak self] in self?.togglePointerMode() }),
            .init(id: "esc", title: "esc", action: { [weak self] in self?.tapKey(MacKey.escape) }),
            .init(id: "appSwitch", title: "⌘⇥", action: { [weak self] in self?.combo(MacKey.tab, [MacKey.command]) }),
            .init(id: "mission", symbol: "square.grid.2x2", action: { [weak self] in
                self?.combo(MacKey.upArrow, [MacKey.control])
            }),
            .init(id: "ime", title: "한/A", action: { [weak self] in
                guard let self, self.isConnected else { return }
                self.connection.send(.inputSourceToggle)
            }),
            .init(id: "paste", symbol: "doc.on.clipboard", action: { [weak self] in self?.sendClipboardToMac() }),
            .init(id: "zoom", symbol: "arrow.up.left.and.arrow.down.right", action: { [weak self] in
                self?.resetZoom(animated: true)
            }),
            .init(id: "settings", symbol: "slider.horizontal.3", menu: makeSettingsMenu()),
            .init(id: "help", symbol: "questionmark.circle", action: { [weak self] in self?.showHelp() }),
            .init(id: "close", symbol: "xmark", action: { [weak self] in self?.close() }),
        ])
        toolbar.onInteraction = { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            if !self.keyboardView.isFirstResponder { self.keyboardView.becomeFirstResponder() }
        }
        // 처음엔 펼쳐서 보여주고 잠시 뒤 접기
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            self?.toolbar.setExpanded(false, animated: true)
        }
    }

    private var modeSymbol: String {
        settings.pointerMode == .trackpad ? "cursorarrow.rays" : "hand.point.up.left"
    }

    func togglePointerMode() {
        setPointerMode(settings.pointerMode == .trackpad ? .touch : .trackpad)
    }

    func setPointerMode(_ mode: PointerMode) {
        settings.pointerMode = mode
        pointer.mode = mode
        toolbar.update(id: "mode", symbol: modeSymbol)
        refreshSettingsMenu()
        showToast(mode.title)
    }

    func sendClipboardToMac() {
        guard isConnected else { return }
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            showToast("iPad 클립보드에 텍스트가 없습니다")
            return
        }
        connection.send(.clipboard(text: text, paste: true))
        showToast("iPad 클립보드 내용을 Mac에 붙여넣었습니다")
    }

    func refreshSettingsMenu() {
        toolbar.update(id: "settings", menu: makeSettingsMenu())
    }

    /// 스트림 설정을 바꾸고 Mac에 즉시 반영
    func updateStream(_ change: (inout StreamSettings) -> Void) {
        var s = settings.stream
        change(&s)
        guard s != settings.stream else { return }
        let audioChanged = s.audioEnabled != settings.stream.audioEnabled
        settings.stream = s
        if isConnected {
            // 밖에서 접속 중이면 원격용 상한을 적용해서 보냄 (저장된 설정은 그대로)
            let effective = (isRemoteSession && settings.autoRemoteQuality) ? s.remoteAdjusted() : s
            connection.send(.streamSettings(effective))
            if audioChanged {
                if s.audioEnabled { audioPlayer.start() } else { audioPlayer.stop() }
            }
        }
        refreshSettingsMenu()
        updateCursorLayer()
    }

    func makeSettingsMenu() -> UIMenu {
        let s = settings.stream

        let modes = DisplayMode.allCases.map { mode in
            UIAction(title: mode.title, state: s.displayMode == mode ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.displayMode = mode }
            }
        }
        let scales = ClientSettings.desktopScaleOptions.map { option -> UIAction in
            let (value, title) = option
            return UIAction(title: title, state: abs(s.desktopScale - value) < 0.01 ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.desktopScale = value }
            }
        }
        let bitrates = ClientSettings.bitrateOptions.map { mbps in
            UIAction(title: "\(mbps) Mbps", state: s.maxBitrateMbps == mbps ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.maxBitrateMbps = mbps }
            }
        }
        let resolutions = ClientSettings.resolutionOptions.map { option -> UIAction in
            let (value, title) = option
            return UIAction(title: title, state: abs(s.resolutionScale - value) < 0.01 ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.resolutionScale = value }
            }
        }
        let rates = ClientSettings.frameRateOptions.map { fps in
            UIAction(title: "\(fps) fps", state: s.frameRate == fps ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.frameRate = fps }
            }
        }
        let codecs = VideoCodec.allCases.map { codec in
            UIAction(title: codec.title, state: s.codec == codec ? .on : .off) { [weak self] _ in
                self?.updateStream { $0.codec = codec }
            }
        }
        let pointerModes = PointerMode.allCases.map { mode in
            UIAction(title: mode.title, state: settings.pointerMode == mode ? .on : .off) { [weak self] _ in
                self?.setPointerMode(mode)
            }
        }
        let cursor = UIAction(title: "커서를 iPad에서 그리기 (커서 지연 없음)",
                              state: s.localCursor ? .on : .off) { [weak self] _ in
            self?.updateStream { $0.localCursor.toggle() }
        }
        let audio = UIAction(title: "Mac 소리를 iPad로 듣기",
                             image: UIImage(systemName: s.audioEnabled ? "speaker.wave.2.fill" : "speaker.slash"),
                             state: s.audioEnabled ? .on : .off) { [weak self] _ in
            self?.updateStream { $0.audioEnabled.toggle() }
        }
        let remoteQuality = UIAction(title: "밖에서 접속하면 화질 자동 조정",
                                     state: settings.autoRemoteQuality ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.settings.autoRemoteQuality.toggle()
            if self.isConnected && self.isRemoteSession {
                let s = self.settings.stream
                self.connection.send(.streamSettings(self.settings.autoRemoteQuality ? s.remoteAdjusted() : s))
            }
            self.refreshSettingsMenu()
        }
        let stats = UIAction(title: "연결 정보 표시 (지연·fps)",
                             state: settings.showStats ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.settings.showStats.toggle()
            if !self.settings.showStats { self.statsLabel.isHidden = true }
            self.refreshSettingsMenu()
        }

        return UIMenu(title: "", children: [
            UIMenu(title: "화면 모드", image: UIImage(systemName: "rectangle.on.rectangle"), children: modes),
            UIMenu(title: "Mac 화면 크기", image: UIImage(systemName: "textformat.size"), children: scales),
            UIMenu(title: "화질 (최대 비트레이트)", image: UIImage(systemName: "sparkles.tv"), children: bitrates),
            UIMenu(title: "스트림 해상도", image: UIImage(systemName: "rectangle.compress.vertical"), children: resolutions),
            UIMenu(title: "프레임레이트", image: UIImage(systemName: "speedometer"), children: rates),
            UIMenu(title: "코덱", image: UIImage(systemName: "film"), children: codecs),
            UIMenu(title: "입력", options: .displayInline, children: pointerModes + [cursor]),
            UIMenu(title: "", options: .displayInline, children: [audio, remoteQuality, stats]),
        ])
    }

    // MARK: 도움말

    func showHelp() {
        let text = """
        [트랙패드 모드]
        • 한 손가락으로 밀기: 커서 이동
        • 탭: 클릭 / 빠르게 두 번: 더블클릭
        • 두 손가락 탭: 우클릭
        • 길게 누른 뒤 밀기: 드래그
        • 두 손가락으로 밀기: 스크롤
        • 핀치: 화면 확대 (툴바에서 원래대로)

        [터치 모드]
        • 탭: 그 위치 클릭 / 끌기: 드래그 / 길게 누르기: 우클릭

        [키보드]
        • 하드웨어 키보드는 누르는 순간 Mac에 전달됩니다. 한글 조합은 Mac이 하므로 지연이 없습니다.
        • 한/영 전환: Caps Lock (iPad 설정 > 일반 > 키보드 > 하드웨어 키보드에서 'Caps Lock으로 언어 전환'을 끄세요)
        • ⌘Tab·Spotlight처럼 iPad가 가로채는 단축키는 툴바 버튼을 쓰세요.
        """
        overlay.show(title: "사용법", message: text, spinner: false, alignment: .left,
                     primary: ("확인", { [weak self] in
                         self?.overlay.hide()
                         self?.keyboardView.becomeFirstResponder()
                     }))
    }

    func showHelpIfFirstTime() {
        let key = "didShowSessionHelp"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        showHelp()
    }
}
