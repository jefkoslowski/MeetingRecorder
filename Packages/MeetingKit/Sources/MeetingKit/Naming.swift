import Foundation

public enum Naming {
    /// Replaces characters that cannot live in a file name and trims spaces and
    /// dots at the edges. An empty result is "Meeting".
    public static func safeName(_ text: String) -> String {
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        let cleaned = String(text.map { forbidden.contains($0) ? "-" : $0 })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return trimmed.isEmpty ? "Meeting" : trimmed
    }

    /// `YYYYMMDDHHMM name`, in the given calendar's local time.
    public static func folderName(startedAt: Date, title: String, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: startedAt)
        let stamp = String(format: "%04d%02d%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        return "\(stamp) \(safeName(title))"
    }

    /// The default title of a new recording, e.g. "Meeting 14:05".
    public static func formatElapsed(_ seconds: Int) -> String {
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
