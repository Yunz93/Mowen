// SPDX-License-Identifier: MPL-2.0
import AppKit
import Observation

/// Installation outlives the sheet, including when the user cancels a quit.
@MainActor @Observable
final class UpdateRestart {
    private enum Phase { case idle, ready, dismissing, quitting, deferred, launched }
    private var phase = Phase.idle
    private(set) var error: String?
    private let launch: () throws -> Void

    init(launch: @escaping () throws -> Void = { try UpdateRestart.helper().run() }) {
        self.launch = launch
    }

    var required: Bool { phase != .idle && phase != .launched }
    var requested: Bool { phase == .dismissing }

    func installed() {
        phase = .ready
        error = nil
    }

    func request() -> Bool {
        guard phase == .ready else { return false }
        phase = .dismissing
        error = nil
        return true
    }

    func afterDismissal(busy: Bool, terminate: () -> Void) {
        guard requested else { return }
        guard !busy else { phase = .ready; return }
        phase = .quitting
        terminate()
        // If AppKit declined the request before consulting the delegate,
        // a subsequent ordinary Quit must not unexpectedly relaunch the app.
        if phase == .quitting { failed() }
    }

    func resolve(_ decision: NSApplication.TerminateReply) -> NSApplication.TerminateReply {
        guard phase == .quitting || phase == .deferred else { return decision }
        if decision == .terminateLater {
            phase = .deferred
        } else if decision == .terminateNow {
            do {
                try launch()
                phase = .launched
            } catch {
                failed()
                return .terminateCancel
            }
        } else {
            phase = .ready
        }
        return decision
    }

    private func failed() {
        phase = .ready
        error = "未能自动重启。请重试，或退出后重新打开墨问。"
    }

    nonisolated static func helper(app: URL = Bundle.main.bundleURL) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for SQLite and terminal sessions to close. Pass the app path as
        // a separate argument so spaces and shell metacharacters stay literal.
        process.arguments = ["-c", """
            while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.25; done
            exec /usr/bin/open -n "$2"
            """, "mowen-relaunch", String(ProcessInfo.processInfo.processIdentifier), app.path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}
