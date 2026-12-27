import Foundation
import ZeusDesktop

/// "Find the moment in clip.mp4 where a green circle is visible": clicking around on the timeline misses short scenes.
enum VideoMoment {
    /// How often the stills go along with a step, as each picture costs time.
    static let maxShown = 3

    static func applies(to goal: String) -> Bool {
        let text = goal.lowercased()
        return text.contains(/\b(?:video|clip|movie|film|recording)\b|\.(?:mp4|mov|m4v)\b/)
            && text.contains(/\b(?:moment|scene|part|place|point|spot|second|minute|frame|time)s?\b[^.;]{0,40}? (?:where|when|in which|at which|that shows|with)\b|\b(?:find|show me|jump to|go to|skip to|tell me) (?:where|when)\b/)
    }

    /// The video that the request names with its path.
    static func file(in goal: String, home: String = NSHomeDirectory()) -> URL? {
        guard let match = goal.firstMatch(of: /(?:^|[\s"'“(])((?:~\/|\/)[^\n"“”]*?\.(?:mp4|mov|m4v))\b/.ignoresCase()) else { return nil }
        let path = String(match.1)
        return URL(fileURLWithPath: path.hasPrefix("~") ? home + path.dropFirst() : path)
    }

    static func isInFront(_ file: URL, title: String) -> Bool {
        title.localizedCaseInsensitiveContains(file.deletingPathExtension().lastPathComponent)
    }

    static func note(_ stills: VideoStills, name: String) -> String {
        "This second picture is no zoom. It shows stills of the whole video \(name), in order from left to right and top to bottom, with the time on each. "
            + "The video is \(VideoStills.clock(stills.length)) long, and a still is taken every \(String(format: "%.1f", stills.spacing)) seconds. "
            + "Find the still that shows what the person wants, then click on the video's timeline at that time (time ÷ length of the way along it), "
            + "pause, and check in the video itself that the scene is there. "
            + "If no still shows it, it may be shorter than the time between two stills: look between them before you say that it is not there."
    }

    static let stepEvenly = "To find a moment in a video, go through it from start to end in even steps of a few seconds and look at each picture. "
        + "Do not jump back and forth: a short scene is missed that way. Note the times that you have looked at."
}
