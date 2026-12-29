import Foundation
import TranscriptionCore

/// A local, bounded pass before selecting a transcription backend. Never
/// collapse the multilingual distribution into a forced binary decision.
enum RecordingLanguageDetector {
    enum Failure: LocalizedError {
        case missing, download, speech, uncertain, unavailable, changed, timeout

        var errorDescription: String? {
            switch self {
            case .missing: return "Download the language detector in Settings → Models or choose a language."
            case .download: return "The detector download failed. Retry in Settings → Models or choose a language."
            case .speech: return "There was too little clear speech to identify the language."
            case .uncertain: return "No clear match for Hebrew or English. The speech may be mixed or in another language."
            case .unavailable: return "The local language detector could not read this recording."
            case .changed: return "Transcription settings changed during detection. Choose a language to continue."
            case .timeout: return "Language detection took too long. Choose a language to continue."
            }
        }
    }

    static func decide(_ scores: [[String: Float]]) throws -> RecordingLanguage {
        var votes: [RecordingLanguage: Int] = [:]
        for distribution in scores {
            let top = distribution.sorted { $0.value > $1.value }
            guard let winner = top.first, winner.value >= 0.8,
                  winner.value - (top.dropFirst().first?.value ?? 0) >= 0.2,
                  let language = RecordingLanguage(rawValue: winner.key) else { continue }
            votes[language, default: 0] += 1
        }
        guard let match = votes.first(where: { $0.value * 10 >= scores.count * 7 })
        else { throw Failure.uncertain }
        return match.key
    }

    /// Divide voiced time into roughly six-second sections. Use all of a
    /// short recording's speech, or the middle six seconds of each tenth.
    static func windows(speech: [Range<Int>], rate: Int) throws -> [[Range<Int>]] {
        let total = speech.reduce(0) { $0 + $1.count }
        guard total >= rate else { throw Failure.speech }
        let target = 6 * rate
        let count = min(10, max(1, (total + target / 2) / target))
        return (0..<count).map { index in
            let start = total * index / count
            let end = total * (index + 1) / count
            let padding = total > 10 * target ? (end - start - target) / 2 : 0
            let slice = (start + padding)..<(end - padding)
            var offset = 0
            return speech.compactMap { range -> Range<Int>? in
                defer { offset += range.count }
                let part = slice.clamped(to: offset..<(offset + range.count))
                guard !part.isEmpty else { return nil }
                let lower = range.lowerBound + part.lowerBound - offset
                return lower..<(lower + part.count)
            }
        }
    }

    static func detect(_ samples: [Float], model: URL, vad: any SpeechDetecting,
                       cancelled: @Sendable () -> Bool) async throws -> RecordingLanguage {
        let deadline = ContinuousClock.now + .seconds(180)
        func check() throws {
            if cancelled() || Task.isCancelled { throw CancellationError() }
            if ContinuousClock.now >= deadline { throw Failure.timeout }
        }
        let rate = Int(WhisperAudioFormat.sampleRate)
        let block = rate * 60
        var speech: [Range<Int>] = []
        for start in stride(from: 0, to: samples.count, by: block) {
            try check()
            let end = min(samples.count, start + block)
            let audio = SpeechChunking.detectionCopy(Array(samples[start..<end]))
            guard let spans = await vad.speechSegments(audio) else { throw Failure.unavailable }
            for span in spans {
                let lower = max(speech.last?.upperBound ?? 0, start + Int(span.start * Double(rate)))
                let upper = min(end, start + Int(span.end * Double(rate)))
                if upper > max(start, lower) { speech.append(max(start, lower)..<upper) }
            }
        }
        let excerpts = try windows(speech: speech, rate: rate)
        try check()
        let engine = WhisperEngine()
        var scores: [[String: Float]] = []
        do {
            try ModelManager.verifySHA256(at: model, expected: WhisperModel.languageDetector.sha256)
            try await engine.loadIfNeeded(modelURL: model, displayName: WhisperModel.languageDetector.displayName)
            for excerpt in excerpts {
                try check()
                let audio = excerpt.flatMap { samples[$0] }
                scores.append(try await engine.languageScores(samples: audio))
            }
        } catch {
            await engine.unload()
            throw error
        }
        await engine.unload()
        try check()
        return try decide(scores)
    }
}
