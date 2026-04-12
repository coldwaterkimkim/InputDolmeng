import AppKit

final class ControlPanelController: NSWindowController {
    var onQuit: (() -> Void)?

    private let stateLabel = NSTextField(labelWithString: "State: --")
    private let sourceLabel = NSTextField(labelWithString: "Source: --")
    private let overlayLabel = NSTextField(labelWithString: "Overlay: A / Display Panels")

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 126),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )

        panel.title = "InputAwareness"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.center()

        super.init(window: panel)
        configureUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func showIfNeeded() {
        guard let window else { return }
        if !window.isVisible {
            showWindow(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func update(snapshot: InputSourceSnapshot) {
        stateLabel.stringValue = "State: \(snapshot.state.displayLabel)"
        sourceLabel.stringValue = "Source: \(snapshot.localizedName)"
    }

    private func configureUI() {
        guard let contentView = window?.contentView else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "InputAwareness Control")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)

        stateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        sourceLabel.font = .systemFont(ofSize: 11)
        sourceLabel.textColor = .secondaryLabelColor
        overlayLabel.font = .systemFont(ofSize: 11)
        overlayLabel.textColor = .secondaryLabelColor

        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8

        let quitButton = NSButton(title: "Quit", target: self, action: #selector(handleQuit))
        quitButton.bezelStyle = .rounded

        buttonRow.addArrangedSubview(NSView())
        buttonRow.addArrangedSubview(quitButton)

        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(stateLabel)
        stack.addArrangedSubview(sourceLabel)
        stack.addArrangedSubview(overlayLabel)
        stack.addArrangedSubview(buttonRow)

        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -16),
        ])
    }

    @objc
    private func handleQuit() {
        onQuit?()
    }
}
