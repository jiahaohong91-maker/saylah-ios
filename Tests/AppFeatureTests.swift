import UIKit
import XCTest
import SayLahCore
@testable import SayLah

/// Features that live in the app: voice notes and sharing My words.
@MainActor
final class AppFeatureTests: XCTestCase {
    private func waitUntil(_ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    func testVoiceNoteIsWrittenUpAndSavedAsAFile() async throws {
        XCTAssertTrue(TestSupport.fake, "these tests need the stand-in microphone (SAYLAH_FAKE=1 in the test settings)")
        guard TestSupport.fake else { return }
        let app = AppModel.shared
        defer {
            app.dictation.cancel()
            app.dictation.shutdownMic()
        }
        app.finishSetupForTests()
        app.dictation.clearError()
        let before = app.history.count

        await app.dictation.start(style: nil, source: .note)
        XCTAssertEqual(app.dictation.phase, .listening)
        // Long enough for the stand-in microphone to be heard even when the test Mac is busy:
        // on a loaded machine 1.2 seconds sometimes ended with nothing recorded.
        try await Task.sleep(nanoseconds: 3_000_000_000)
        app.dictation.stop()
        await waitUntil("the note is written") { !app.dictation.isBusy }

        XCTAssertEqual(app.history.count, before + 1)
        let entry = try XCTUnwrap(app.history.first)
        XCTAssertEqual(entry.source, "note")
        XCTAssertTrue(app.dictation.lastWasNote)
        XCTAssertTrue(app.dictation.lastNote.contains("Notes"), "it says where the file went: \(app.dictation.lastNote)")
        XCTAssertFalse(app.canLearn(from: entry.id), "a note is not kept as a voice sample")

        let notes = FolderSaver.documents.appendingPathComponent("Notes", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: notes.path)) ?? []
        let mine = files.filter { $0.hasSuffix(".txt") && $0.contains("Tomorrow can meet") }
        XCTAssertFalse(mine.isEmpty, "the note is a text file named after its first line; found \(files)")
        for name in mine { try? FileManager.default.removeItem(at: notes.appendingPathComponent(name)) }
        app.deleteHistory(entry.id)
    }

    func testMyWordsCanBeSharedAndImported() throws {
        let app = AppModel.shared
        let word = "Zzyzx\(Int.random(in: 1000...9999))"
        XCTAssertTrue(app.saveCorrection(Correction(heard: "zizzix", meant: word, note: "a test word")))
        let file = try XCTUnwrap(app.wordsFile(), "there is a file to share")
        let saved = try XCTUnwrap(app.corrections.first { $0.meant == word })
        app.deleteCorrection(saved.id)
        XCTAssertFalse(app.corrections.contains { $0.meant == word })

        app.importWords(from: file)
        let back = try XCTUnwrap(app.corrections.first { $0.meant == word }, "the shared word came back")
        XCTAssertEqual(back.heard, "zizzix")
        XCTAssertEqual(back.note, "a test word")
        let count = app.corrections.count
        app.importWords(from: file)
        XCTAssertEqual(app.corrections.count, count, "importing the same list twice adds nothing")
        app.deleteCorrection(back.id)
    }
}
