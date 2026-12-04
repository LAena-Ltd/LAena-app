import UIKit

protocol KeyboardCaptureDelegate: AnyObject {
    /// 하드웨어 키보드: 누르는 순간/떼는 순간 바로 호출 (HID 사용 코드)
    func keyboardCapture(hidUsage: Int, down: Bool)
    /// 소프트웨어 키보드: 완성된 글자
    func keyboardCapture(insertText text: String)
    func keyboardCaptureDeleteBackward()
}

/// 키 입력을 가로채는 보이지 않는 뷰.
/// 하드웨어 키보드는 텍스트 입력 시스템(IME)을 거치지 않고 pressesBegan/Ended로 키코드를 그대로 받는다.
/// → 한글 조합을 iPad가 아니라 Mac이 하므로 지연이 없고, 키를 누르는 즉시 Mac에 전달된다.
final class KeyboardCaptureView: UIView, UIKeyInput {
    weak var delegate: KeyboardCaptureDelegate?

    /// 소프트웨어 키보드 위에 붙는 보조 키 막대
    var accessoryBar: UIView?

    var softwareKeyboardVisible = false {
        didSet {
            guard oldValue != softwareKeyboardVisible else { return }
            reloadInputViews()
            if softwareKeyboardVisible && !isFirstResponder { becomeFirstResponder() }
        }
    }

    /// 크기 0의 입력 뷰 → 화면 키보드를 숨긴 채 키 입력만 받음
    private let hiddenInputView = UIView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        // 하드웨어 키보드 연결 시 나타나는 단축키 막대 숨김
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { softwareKeyboardVisible ? nil : hiddenInputView }
    override var inputAccessoryView: UIView? { softwareKeyboardVisible ? accessoryBar : nil }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // 복사/붙여넣기 등 iPad 기본 단축키가 가로채지 않도록
        false
    }

    // MARK: UITextInputTraits (자동 수정 등 모두 끔)
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    // MARK: UIKeyInput (소프트웨어 키보드)
    var hasText: Bool { true }

    func insertText(_ text: String) {
        delegate?.keyboardCapture(insertText: text)
    }

    func deleteBackward() {
        delegate?.keyboardCaptureDeleteBackward()
    }

    // MARK: 하드웨어 키보드 (즉시 전송)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, down: true)
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, down: false)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forward(presses, down: false)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let keyless = presses.filter { $0.key == nil }
        if !keyless.isEmpty { super.pressesChanged(keyless, with: event) }
    }

    /// 키가 있는 press는 직접 처리하고, 나머지(리모컨 버튼 등)는 돌려준다
    private func forward(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        var rest = Set<UIPress>()
        for press in presses {
            if let key = press.key {
                delegate?.keyboardCapture(hidUsage: key.keyCode.rawValue, down: down)
            } else {
                rest.insert(press)
            }
        }
        return rest
    }
}
