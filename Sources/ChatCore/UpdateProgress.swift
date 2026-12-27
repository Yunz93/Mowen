// SPDX-License-Identifier: MPL-2.0
import Foundation

package struct DownloadProgress: Equatable, Sendable {
    package let received: Int64
    package let total: Int64?

    package init(received: Int64 = 0, total: Int64 = 0) {
        self.received = max(0, received)
        self.total = total > 0 && total >= received ? total : nil
    }

    package var fraction: Double? { total.map { Double(received) / Double($0) } }
}

package enum InstallPhase: Sendable {
    case checksum, unpacking, signature, engineProbe, installing
}

// Async URLSession downloads deliver the file to the caller instead of invoking
// download-delegate callbacks. Sample the underlying task at most ten times/s.
final class UpdateDownloadObserver: NSObject, URLSessionTaskDelegate {
    private let report: @Sendable (DownloadProgress) -> Void

    init(report: @escaping @Sendable (DownloadProgress) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        Task { [report] in
            var previous = DownloadProgress()
            while task.state != .completed && task.state != .canceling {
                let value = DownloadProgress(received: task.countOfBytesReceived,
                                             total: task.countOfBytesExpectedToReceive)
                if value != previous {
                    report(value)
                    previous = value
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }
}
