// Copyright © 2026 xnpty
import AppKit

/// About has an explicit language choice independent of the macOS locale.
@MainActor
final class AboutWindow: NSWindowController {
    private let preferences: UserDefaults
    private let selectorBar = NSSegmentedControl(labels: ["English", "Tiếng Việt"], trackingMode: .selectOne,
                                                  target: nil, action: nil)
    private let version = NSTextField(labelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let guide = NSButton()
    private let licenses = NSButton()
    private var vietnamese: Bool { selectorBar.selectedSegment == 1 }

    var guideURL: URL {
        let home = MirrorWindowController.repoPage
        return vietnamese ? home.appendingPathComponent("blob/main/README.vi.md") : home
    }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 418, height: 390),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        super.init(window: panel)
        guard let root = panel.contentView else { return }

        func label(_ field: NSTextField, y: CGFloat, height: CGFloat, size: CGFloat,
                   weight: NSFont.Weight, textColor: NSColor = .labelColor) {
            field.frame = CGRect(x: 16, y: y, width: 386, height: height)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.alignment = .center
            field.textColor = textColor
            root.addSubview(field)
        }
        label(NSTextField(labelWithString: "Copyright © 2026 xnpty"), y: 352, height: 18, size: 13,
              weight: .medium, textColor: .secondaryLabelColor)
        let icon = NSImageView(frame: CGRect(x: 155, y: 239, width: 108, height: 108))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = NSApp.applicationIconImage
        icon.setAccessibilityElement(false)
        root.addSubview(icon)
        label(NSTextField(labelWithString: "MirrorGiaCay"), y: 205, height: 34, size: 25, weight: .bold)
        label(version, y: 184, height: 19, size: 13, weight: .regular, textColor: .secondaryLabelColor)
        label(summary, y: 118, height: 49, size: 14, weight: .regular)

        selectorBar.frame = CGRect(x: 102, y: 83, width: 214, height: 27)
        selectorBar.segmentDistribution = .fillEqually
        selectorBar.target = self
        selectorBar.action = #selector(changeLanguage)
        selectorBar.selectedSegment = preferences.string(forKey: "aboutLanguage") == "vi" ? 1 : 0
        root.addSubview(selectorBar)
        for (button, x, action) in [(guide, 65.0, #selector(openGuide)), (licenses, 211.0, #selector(openLicenses))] {
            button.frame = CGRect(x: x, y: 21, width: 142, height: 34)
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            root.addSubview(button)
        }
        refresh()
        panel.center()
    }

    required init?(coder: NSCoder) { fatalError("Use init(preferences:)") }

    @objc private func changeLanguage() {
        preferences.set(vietnamese ? "vi" : "en", forKey: "aboutLanguage")
        refresh()
    }

    private func refresh() {
        let number = UpdateChecker.currentVersion
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        window?.title = vietnamese ? "Giới thiệu MirrorGiaCay" : "About MirrorGiaCay"
        version.stringValue = (vietnamese ? "Phiên bản " : "Version ") + number + (build.map { " (\($0))" } ?? "")
        summary.stringValue = vietnamese
            ? "Phản chiếu và điều khiển iPhone trên máy Mac\nqua Wi-Fi hoặc USB."
            : "Mirror and control your iPhone from your Mac\nover Wi-Fi or USB."
        guide.title = vietnamese ? "Hướng dẫn" : "User Guide"
        licenses.title = vietnamese ? "Giấy phép" : "Licenses"
        selectorBar.setAccessibilityLabel(vietnamese ? "Ngôn ngữ" : "Language")
    }

    @objc private func openGuide() {
        NSWorkspace.shared.open(guideURL)
    }

    @objc private func openLicenses() {
        if let directory = Bundle.main.resourceURL?.appendingPathComponent("Licenses"),
           FileManager.default.fileExists(atPath: directory.path) {
            NSWorkspace.shared.open(directory)
        } else {
            NSWorkspace.shared.open(MirrorWindowController.repoPage.appendingPathComponent("blob/main/LICENSE"))
        }
    }
}
