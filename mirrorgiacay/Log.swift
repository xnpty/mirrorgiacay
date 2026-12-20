import Foundation
import os

/// Tiny logger: unified log (subsystem "local.mirrorgiacay.app") plus ~/Library/Logs/mirrorgiacay.log,
/// so a non-technical user can attach one file when something goes wrong.
enum Log {
    private static let logger = Logger(subsystem: "local.mirrorgiacay.app", category: "app")
    private static let queue = DispatchQueue(label: "local.mirrorgiacay.app.log")
    private static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("mirrorgiacay.log")
    }()
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func info(_ message: String) {
        #if MIRRORGIACAY_UI_TESTS
        return
        #else
        logger.info("\(message, privacy: .public)")
        append(message)
        #endif
    }

    static func error(_ message: String) {
        #if MIRRORGIACAY_UI_TESTS
        return
        #else
        logger.error("\(message, privacy: .public)")
        append("ERROR " + message)
        #endif
    }

    private static func append(_ message: String) {
        queue.async {
            let line = "\(stamp.string(from: Date())) \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
