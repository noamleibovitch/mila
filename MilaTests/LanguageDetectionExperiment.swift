import Darwin
import Foundation
import TranscriptionCore
import XCTest
@testable import Mila

extension QuickActionsControllerTests {
    /// Temporary validation experiment. Never run in an ordinary app host.
    func test_multilingual_base_on_recording_fixtures() async throws {
        try XCTSkipUnless(CommandLine.arguments.contains("--ui-test-clean-store")
                          && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]?.isEmpty == false,
                          "Network benchmark requires an isolated clean-store test host.")
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packages/TranscriptionCore/Fixtures")
        let vad = try SileroVAD(modelPath: XCTUnwrap(Bundle.main.path(forResource: "ggml-silero-v5.1.2", ofType: "bin")))
        let quiet = try await checkedSpeech(Array(repeating: 0, count: 96_000), using: vad)
        XCTAssertFalse(quiet)
        // SHA-256 and length from the repository's Git LFS pointer at this revision.
        let url = try XCTUnwrap(URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 120
        let client = URLSession(configuration: configuration)
        defer { client.invalidateAndCancel() }
        let (file, response) = try await client.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == 147_951_465 else {
            XCTFail("Unexpected model response")
            return
        }
        try await Task.detached {
            try ModelManager.verifySHA256(at: file, expected: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe")
        }.value

        let engine = WhisperEngine()
        let before = memory()
        let start = ProcessInfo.processInfo.systemUptime
        try await engine.loadIfNeeded(modelURL: file, displayName: "Multilingual Base")
        print("LANGUAGE loadSeconds=\(ProcessInfo.processInfo.systemUptime - start) before=\(before) afterLoad=\(memory())")
        let blank = try await engine.languageScores(samples: Array(repeating: 0, count: 96_000))
        XCTAssertTrue(blank.isEmpty)

        let names = ["he_meeting_summary", "en_meeting_notes", "he_technical", "en_numbers_and_dates"]
        // Treat the alternating clips as independent speech windows spread
        // across a mixed recording. Only clear votes count toward consensus.
        var results = [String]()
        var votes = [String?]()
        for name in names + names {
            try Task.checkCancellation()
            let audio = try WAVReader.loadSamples(url: fixtures.appendingPathComponent(name + ".wav"))
            let speech = try await checkedSpeech(audio, using: vad)
            guard speech else {
                XCTFail("No speech detected in \(name)")
                continue
            }
            let tick = ProcessInfo.processInfo.systemUptime
            let probabilities = try await engine.languageScores(samples: audio)
            let elapsed = ProcessInfo.processInfo.systemUptime - tick
            XCTAssertGreaterThan(probabilities.count, 90)
            XCTAssertEqual(probabilities.values.reduce(0, +), 1, accuracy: 0.001)
            let top = probabilities.sorted { $0.value > $1.value }
            let winner = try XCTUnwrap(top.first)
            let runnerUp = try XCTUnwrap(top.dropFirst().first)
            print("LANGUAGE fixture=\(name) winner=\(winner.key) score=\(winner.value) margin=\(winner.value-runnerUp.value) seconds=\(elapsed) memory=\(memory())")
            XCTAssertEqual(winner.key, String(name.prefix(2)))
            results.append(winner.key)
            votes.append(winner.value >= 0.8 && winner.value - runnerUp.value >= 0.2 ? winner.key : nil)
        }
        XCTAssertEqual(results.filter { $0 == "he" }.count, 4)
        XCTAssertEqual(results.filter { $0 == "en" }.count, 4)
        XCTAssertNil(route(votes))
        XCTAssertNil(route(["ar", "ar", "ar", "he"]))
        XCTAssertNil(route([]))
        XCTAssertEqual(route(["he", "en", "en", "en"]), "en")
        XCTAssertEqual(route(["he", "he", "he", nil]), "he")
        await engine.unload()
        print("LANGUAGE afterUnload=\(memory())")
    }

    private func route(_ votes: [String?]) -> String? {
        guard !votes.isEmpty else { return nil }
        return ["he", "en"].first { language in
            votes.filter { $0 == language }.count * 10 >= votes.count * 7
        }
    }

    private func checkedSpeech(_ audio: [Float], using vad: SileroVAD) async throws -> Bool {
        let spans = await vad.speechSegments(SpeechChunking.detectionCopy(audio))
        let speech = try XCTUnwrap(spans)
        return !speech.isEmpty
    }

    private func memory() -> String {
        var usage = rusage()
        let peak = getrusage(RUSAGE_SELF, &usage) == 0 ? Int(usage.ru_maxrss) : -1
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = status == KERN_SUCCESS ? Int(info.phys_footprint) : -1
        return "peakRSS=\(peak),footprint=\(footprint)"
    }
}
