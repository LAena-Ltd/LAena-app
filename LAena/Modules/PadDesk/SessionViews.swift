import UIKit

/// 세션 화면의 루트 뷰. 연결된 마우스/트랙패드 클릭(indirect pointer)을 전달한다.
final class SessionRootView: UIView {
    var onIndirectBegan: ((UITouch, UIEvent?) -> Void)?
    var onIndirectMoved: ((UITouch) -> Void)?
    var onIndirectEnded: ((UITouch) -> Void)?
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type == .indirectPointer { onIndirectBegan?(t, event) }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type == .indirectPointer { onIndirectMoved?(t) }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type == .indirectPointer { onIndirectEnded?(t) }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type == .indirectPointer { onIndirectEnded?(t) }
        super.touchesCancelled(touches, with: event)
    }
}

// MARK: - 상단 툴바

final class SessionToolbar: UIView {
    struct Item {
        let id: String
        var symbol: String?
        var title: String?
        var menu: UIMenu?
        var action: (() -> Void)?
    }

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
    private let stack = UIStackView()
    private let toggleButton = UIButton(type: .system)
    private var buttons: [String: UIButton] = [:]
    private var itemButtons: [UIButton] = []
    private(set) var expanded = true
    var onInteraction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        blur.layer.cornerRadius = 22
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        stack.axis = .horizontal
        stack.spacing = 2
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -6),
            heightAnchor.constraint(equalToConstant: 44),
        ])

        configure(toggleButton, symbol: "chevron.up", title: nil)
        toggleButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setExpanded(!self.expanded, animated: true)
        }, for: .touchUpInside)
        stack.addArrangedSubview(toggleButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setItems(_ items: [Item]) {
        itemButtons.forEach { $0.removeFromSuperview() }
        itemButtons.removeAll()
        buttons.removeAll()
        for item in items {
            let button = UIButton(type: .system)
            configure(button, symbol: item.symbol, title: item.title)
            if let menu = item.menu {
                button.menu = menu
                button.showsMenuAsPrimaryAction = true
            }
            if let action = item.action {
                button.addAction(UIAction { [weak self] _ in
                    self?.onInteraction?()
                    action()
                }, for: .touchUpInside)
            }
            button.isHidden = !expanded
            stack.insertArrangedSubview(button, at: stack.arrangedSubviews.count - 1)
            buttons[item.id] = button
            itemButtons.append(button)
        }
    }

    func update(id: String, symbol: String? = nil, title: String? = nil, menu: UIMenu? = nil) {
        guard let button = buttons[id] else { return }
        if symbol != nil || title != nil {
            configure(button, symbol: symbol, title: title)
        }
        if let menu { button.menu = menu }
    }

    func setExpanded(_ value: Bool, animated: Bool) {
        expanded = value
        let changes = {
            self.itemButtons.forEach { $0.isHidden = !value }
            self.itemButtons.forEach { $0.alpha = value ? 1 : 0 }
            self.layoutIfNeeded()
        }
        configure(toggleButton, symbol: value ? "chevron.up" : "chevron.down", title: nil)
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseInOut], animations: changes)
        } else {
            changes()
        }
    }

    private func configure(_ button: UIButton, symbol: String?, title: String?) {
        var config = UIButton.Configuration.plain()
        if let symbol {
            config.image = UIImage(systemName: symbol,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        }
        if let title {
            var attributed = AttributedString(title)
            attributed.font = .systemFont(ofSize: 14, weight: .semibold)
            config.attributedTitle = attributed
        }
        config.baseForegroundColor = .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 9, bottom: 8, trailing: 9)
        button.configuration = config
    }
}

// MARK: - 연결 상태 오버레이

final class StatusOverlayView: UIView {
    private let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    private let spinner = UIActivityIndicatorView(style: .large)
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let buttonStack = UIStackView()
    private var primaryAction: (() -> Void)?
    private var secondaryAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.55)

        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        spinner.color = .white
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        messageLabel.font = .systemFont(ofSize: 14)
        messageLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        buttonStack.axis = .horizontal
        buttonStack.spacing = 12
        buttonStack.distribution = .fillEqually

        let content = UIStackView(arrangedSubviews: [spinner, titleLabel, messageLabel, buttonStack])
        content.axis = .vertical
        content.spacing = 14
        content.alignment = .fill
        content.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(content)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            card.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            content.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 24),
            content.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -22),
            content.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 22),
            content.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(title: String, message: String? = nil, spinner showSpinner: Bool,
              alignment: NSTextAlignment = .center,
              primary: (String, () -> Void)? = nil, secondary: (String, () -> Void)? = nil) {
        titleLabel.text = title
        messageLabel.text = message
        messageLabel.textAlignment = alignment
        messageLabel.isHidden = (message ?? "").isEmpty
        spinner.isHidden = !showSpinner
        if showSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }

        buttonStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        primaryAction = primary?.1
        secondaryAction = secondary?.1
        if let secondary {
            buttonStack.addArrangedSubview(makeButton(secondary.0, filled: false) { [weak self] in self?.secondaryAction?() })
        }
        if let primary {
            buttonStack.addArrangedSubview(makeButton(primary.0, filled: true) { [weak self] in self?.primaryAction?() })
        }
        buttonStack.isHidden = buttonStack.arrangedSubviews.isEmpty
        isHidden = false
        superview?.bringSubviewToFront(self)
        UIView.animate(withDuration: 0.2) { self.alpha = 1 }
    }

    func hide() {
        guard !isHidden else { return }
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in
            if self.alpha == 0 { self.isHidden = true }
        }
    }

    private func makeButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
        var config = filled ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .large
        config.buttonSize = .large
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}

// MARK: - 소프트웨어 키보드 보조 키

final class KeyAccessoryBar: UIInputView {
    var onKey: ((UInt16) -> Void)?
    var onHide: (() -> Void)?
    /// 고정(sticky) 수정키 상태가 바뀜
    var onModifiersChanged: ((Set<UInt16>) -> Void)?
    private(set) var stickyModifiers = Set<UInt16>()
    private var modifierButtons: [UInt16: UIButton] = [:]

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        autoresizingMask = [.flexibleWidth]
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fillProportionally
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])

        stack.addArrangedSubview(key("esc") { [weak self] in self?.onKey?(MacKey.escape) })
        stack.addArrangedSubview(key("tab") { [weak self] in self?.onKey?(MacKey.tab) })
        for (title, code) in [("control", MacKey.control), ("option", MacKey.option), ("command", MacKey.command), ("shift", MacKey.shift)] {
            let button = key(title) { [weak self] in self?.toggleModifier(code) }
            modifierButtons[code] = button
            stack.addArrangedSubview(button)
        }
        stack.addArrangedSubview(key(symbol: "arrow.left") { [weak self] in self?.onKey?(MacKey.leftArrow) })
        stack.addArrangedSubview(key(symbol: "arrow.up") { [weak self] in self?.onKey?(MacKey.upArrow) })
        stack.addArrangedSubview(key(symbol: "arrow.down") { [weak self] in self?.onKey?(MacKey.downArrow) })
        stack.addArrangedSubview(key(symbol: "arrow.right") { [weak self] in self?.onKey?(MacKey.rightArrow) })
        stack.addArrangedSubview(key(symbol: "keyboard.chevron.compact.down") { [weak self] in self?.onHide?() })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func clearModifiers() {
        stickyModifiers.removeAll()
        refreshModifierButtons()
        onModifiersChanged?(stickyModifiers)
    }

    private func toggleModifier(_ code: UInt16) {
        if stickyModifiers.contains(code) { stickyModifiers.remove(code) } else { stickyModifiers.insert(code) }
        refreshModifierButtons()
        onModifiersChanged?(stickyModifiers)
    }

    private func refreshModifierButtons() {
        for (code, button) in modifierButtons {
            var config = button.configuration
            config?.baseBackgroundColor = stickyModifiers.contains(code) ? .systemBlue : .secondarySystemFill
            button.configuration = config
        }
    }

    private func key(_ title: String? = nil, symbol: String? = nil, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemFill
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        if let title {
            var attributed = AttributedString(title)
            attributed.font = .systemFont(ofSize: 14, weight: .medium)
            config.attributedTitle = attributed
        }
        if let symbol { config.image = UIImage(systemName: symbol) }
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}
