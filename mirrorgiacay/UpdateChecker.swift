import AppKit

/// Manual check for published mirrorgiacay releases.
@MainActor
enum UpdateChecker {
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/xnpty/mirrorgiacay/releases/latest")!
    nonisolated static let latestReleasePage = URL(string: "https://github.com/xnpty/mirrorgiacay/releases/latest")!

    struct Release {
        let version: String
        let page: URL
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func checkNow() {
        fetchLatest { result in
            switch result {
            case .success(nil):
                tell(L("No releases yet", "Chưa có bản phát hành"),
                     L("You’re using mirrorgiacay \(currentVersion).",
                       "Bạn đang dùng mirrorgiacay \(currentVersion)."))
            case .success(let release?):
                if isNewer(release.version, than: currentVersion) {
                    offer(release)
                } else {
                    tell(L("No newer release", "Chưa có phiên bản mới"),
                         L("You’re using mirrorgiacay \(currentVersion).",
                           "Bạn đang dùng mirrorgiacay \(currentVersion)."))
                }
            case .failure(let error):
                tell(L("Couldn't check for releases", "Không thể kiểm tra phiên bản"), error.localizedDescription)
            }
        }
    }

    /// True when version `a` is later than `b`, comparing numbers part by part ("1.10" is later than "1.9").
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            let trimmed = v.hasPrefix("v") ? String(v.dropFirst()) : v
            return trimmed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Reads the latest release's tag and page from GitHub. `done` runs on the main thread.
    static func fetchLatest(_ done: @escaping @MainActor (Result<Release?, Error>) -> Void) {
        var request = URLRequest(url: latestReleaseAPI, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("mirrorgiacay/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: Result<Release?, Error>
            if let error {
                result = .failure(error)
            } else if (response as? HTTPURLResponse)?.statusCode == 404 {
                // A new project has a source tree before its first tagged release.
                result = .success(nil)
            } else if let data, (response as? HTTPURLResponse)?.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String {
                let page = latestReleasePage
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                result = .success(Release(version: version, page: page))
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                result = .failure(NSError(domain: "mirrorgiacay", code: status, userInfo: [
                    NSLocalizedDescriptionKey: "GitHub didn't answer as expected (status \(status)). Try again later.",
                ]))
            }
            switch result {
            case .success(nil): Log.info("No published releases")
            case .success(let release?): Log.info("Latest release is \(release.version)")
            case .failure(let error): Log.info("Update check failed: \(error.localizedDescription)")
            }
            Task { @MainActor in done(result) }
        }.resume()
    }

    private static func offer(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = L("mirrorgiacay \(release.version) is available", "Đã có mirrorgiacay \(release.version)")
        alert.informativeText = L("You’re using version \(currentVersion). View the changes before updating.",
                                  "Bạn đang dùng phiên bản \(currentVersion). Xem các thay đổi trước khi cập nhật.")
        alert.addButton(withTitle: L("View Release", "Xem phiên bản"))
        alert.addButton(withTitle: L("Cancel", "Hủy"))
        present(alert) { response in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    private static func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        present(alert) { _ in }
    }

    /// As a sheet on the front window, so the mirrored picture keeps running behind it.
    private static func present(_ alert: NSAlert, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
        }
    }
}
