import Foundation

/// An invitation gives a candidate, not proof of attendance. A name is
/// offered only when all other voices can be matched to distinct invitees.
@MainActor
enum CalendarSpeakerSuggestion {
    static func make(for recording: Recording, myName: String?) -> SpeakerNameSuggestion? {
        guard SpeakerNameSuggester.isEligible(recording),
              let attendees = recording.calendarEvent?.attendees else { return nil }
        let speakers = SpeakerNameSuggester.distinctSpeakers(in: recording)
        let unnamed = SpeakerNameSuggester.unnamedSpeakers(in: recording)
        guard speakers.count >= 2, attendees.count == speakers.count,
              unnamed.count == 1, let target = unnamed.first else { return nil }

        let named = speakers.compactMap { recording.speakerNames[$0].flatMap(normalized) }
        let knownNames = Set(named)
        guard knownNames.count == speakers.count - 1 else { return nil }

        var matched: Set<String> = []
        var candidate: String?
        for attendee in attendees {
            let name = attendee.isCurrentUser == true
                ? myName.flatMap(cleaned) ?? displayName(for: attendee)
                : displayName(for: attendee)
            let aliases = [name, attendee.name, attendee.email].compactMap { $0.flatMap(normalized) }
            let matches = knownNames.intersection(aliases)
            if let match = matches.first {
                guard matches.count == 1, matched.insert(match).inserted else { return nil }
            } else {
                guard candidate == nil, let name else { return nil }
                candidate = name
            }
        }
        guard matched == knownNames, let candidate else { return nil }
        return SpeakerNameSuggestion(speaker: target, name: candidate, evidence: "", origin: .calendarInvite)
    }

    private static func displayName(for attendee: CalendarEventMatch.Attendee) -> String? {
        if let name = cleaned(attendee.name), !name.contains("@") { return name }
        let address = attendee.email ?? attendee.name
        guard let at = address.firstIndex(of: "@") else { return nil }
        let parts = address[..<at].split(whereSeparator: { ".-_".contains($0) })
        guard parts.count >= 2, parts.allSatisfy({ $0.allSatisfy(\.isLetter) }) else { return nil }
        return parts.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: " ")
    }

    private static func cleaned(_ value: String) -> String? {
        let words = value.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    private static func normalized(_ value: String) -> String? {
        cleaned(value)?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
