import Foundation

public enum EventClassifier {
    /// Conservative keyword classifier for untrusted announcement text.
    /// Explicitly avoids letting unrelated posts trigger reset alerts.
    public static func classify(text: String, fallbackHint: Bool = false) -> EventClassification {
        let lower = text.lowercased()

        // Banked resets
        if lower.contains("banked reset") || lower.contains("banked credit") {
            if lower.contains("is online") || lower.contains("available now") || lower.contains("live now") || lower.contains("granted") {
                return .bankedResetAvailable
            }
            return .bankedResetAnnounced
        }

        // Permanent limit / quota policy changes (not resets)
        if (lower.contains("2x") || lower.contains("permanent") || lower.contains("doubled") || lower.contains("higher limit"))
            && !lower.contains("reset") {
            return .permanentLimitChange
        }

        // Confirmed / completed reset
        let confirmedPhrases = [
            "done now", "got through", "has been reset", "limits reset", "reset is complete",
            "reset complete", "something was pressed", "button pressed", "all reset"
        ]
        if confirmedPhrases.contains(where: { lower.contains($0) }) {
            return .resetConfirmed
        }

        // Rolling out / propagating
        let rolloutPhrases = [
            "rolling out", "propagating", "10-15 minutes", "10–15 minutes",
            "taking effect", "in progress", "stuck, working"
        ]
        if rolloutPhrases.contains(where: { lower.contains($0) }) && lower.contains("reset") {
            return .resetPropagating
        }

        // Official future announcement
        let announcePhrases = [
            "tomorrow there is another", "lands by", "scheduled for", "reset at",
            "resetting at", "will reset", "another reset tomorrow",
            "reset tomorrow", "reset today", "reset tonight",
            "reset sometime", "reset this afternoon", "reset this evening", "reset this morning"
        ]
        if announcePhrases.contains(where: { lower.contains($0) }) {
            return .officialAnnouncement
        }

        // Hint or teaser
        let hintPhrases = [
            "cooking", "surprise", "gift", "button", "might reset", "thinking about a reset",
            "holiday", "milestone", "big week", "reset soon", "incoming reset"
        ]
        if lower.contains("reset") && hintPhrases.contains(where: { lower.contains($0) }) {
            return .officialHint
        }

        if fallbackHint && lower.contains("reset") {
            return .officialHint
        }

        return .unrelated
    }
}
