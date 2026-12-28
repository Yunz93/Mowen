// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import XCTest
@testable import ChatCore
@testable import Mowen

final class DialogTests: XCTestCase {
    private var english: Bool { LanguageSettings.shared.resolved == .english }

    func testCommitSummarySeparatesDestinationAndLiteralMessage() {
        let subject = "Release *beta*\n保留换行"
        for push in [false, true] {
            let changes = [GitChange(path: "A.md", status: "MM"), GitChange(path: "B", status: "??")]
            let prompt = GitPrompt(.commit(subject, push: push), changes: changes)
            XCTAssertEqual(prompt.detail, subject + "\nA.md")
            XCTAssertEqual(prompt.push, push)
            XCTAssertEqual(prompt.confirm, push ? tr("提交并推送") : tr("提交"))
            XCTAssertTrue(prompt.message.contains(english ? "1" : "1 个"))
            XCTAssertTrue(prompt.message.contains(english ? "staged" : "已暂存"))
            XCTAssertEqual(prompt.message.contains(english ? "push" : "推送"), push)
            XCTAssertFalse(prompt.destructive)
        }
        XCTAssertTrue(GitPrompt(.push, changes: []).push)
        XCTAssertFalse(GitPrompt(.initialize, changes: []).push)
    }

    func testRestoreShowsRiskAndTarget() {
        let file = GitChange(path: "目录/草稿.md", status: " M")
        XCTAssertFalse(GitPrompt(.commit("调整", push: false), changes: [file]).message.contains(english ? "untracked" : "未跟踪"))
        let single = GitPrompt(.restore([file]), changes: [file])
        XCTAssertTrue(single.destructive)
        XCTAssertEqual(single.detail, file.path)
        XCTAssertTrue(single.message.contains(english ? "lost" : "丢失"))
        let batch = GitPrompt(.restore([file, GitChange(path: "B", status: "??")]), changes: [])
        XCTAssertTrue(batch.destructive)
        XCTAssertTrue(batch.message.contains(english ? "2" : "2 项"))
        XCTAssertNil(batch.detail)
    }

    @MainActor
    func testRemoteEditorFitsLongRepositoryAndURL() {
        let component = String(repeating: "project-name-", count: 40)
        let git = WorkspaceGit(root: URL(fileURLWithPath: "/tmp/" + component))
        let address = "https://example.invalid/" + component
        let origin = GitOrigin(config: "remote.origin.url\n" + address + "\0", push: address)
        let host = NSHostingView(rootView: GitOriginEditor(git: git, origin: origin))
        XCTAssertEqual(host.fittingSize.width, 454, accuracy: 1)
        XCTAssertLessThanOrEqual(host.fittingSize.height, 450)
    }

    @MainActor
    func testLongGitDetailsStayInsideShortWindow() {
        func measure(_ text: String) -> CGSize {
            let root = URL(fileURLWithPath: "/tmp/五子棋")
            let dialog = GitConfirmation(action: .commit(text, push: false), root: root, summary: nil) {}
            return NSHostingView(rootView: dialog).fittingSize
        }
        let short = measure("提交")
        let long = measure(String(repeating: "多行说明 Long subject\n", count: 100))
        XCTAssertEqual(short.width, 454, accuracy: 1)
        XCTAssertEqual(long.width, short.width, accuracy: 1)
        XCTAssertGreaterThan(long.height, short.height)
        XCTAssertLessThanOrEqual(long.height, 450)
    }
}
