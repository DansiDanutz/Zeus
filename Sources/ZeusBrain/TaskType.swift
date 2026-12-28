import Foundation

/// The kind of work a request asks for, as far as it matters for the choice of a model.
public enum TaskType: String, Codable, Sendable, CaseIterable {
    case coding, media, messages, documents, web, desktop

    /// Long work in professional tools, where a small model gives up sooner.
    var needsStrongModel: Bool { self == .coding || self == .media }

    public static func of(_ goal: String) -> TaskType {
        // An answer to a question is added behind the request.
        let request = goal.components(separatedBy: "\n\n[USER ANSWER").first ?? goal
        let words = request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let text = " " + words.joined(separator: " ") + " "
        func names(_ phrases: [String]) -> Bool { phrases.contains { text.contains(" \($0) ") } }
        let set = Set(words)
        if names(codingPhrases) || !set.isDisjoint(with: codingWords) { return .coding }
        if names(mediaTools) || (!set.isDisjoint(with: mediaWords) && !set.isDisjoint(with: mediaVerbs)) { return .media }
        if !set.isDisjoint(with: messageWords) { return .messages }
        if !set.isDisjoint(with: documentWords) { return .documents }
        if !set.isDisjoint(with: webWords) || request.contains("://") || names(["look up"]) { return .web }
        return .desktop
    }

    private static let codingPhrases = [
        "t3 code", "vs code", "visual studio", "claude code", "pull request", "source code", "unit test", "unit tests", "the bug", "a bug",
        "android studio", "failing tests", "the code", "my code",
    ]
    private static let codingWords: Set<String> = [
        "codex", "xcode", "cursor", "repo", "repository", "github", "commit", "refactor", "debug", "compile", "python", "javascript", "typescript",
        "swift", "script", "npm", "bugs", "codebase",
    ]
    private static let mediaTools = [
        "davinci", "resolve", "final cut", "premiere", "capcut", "after effects", "imovie", "photoshop", "logic pro", "blender", "lightroom",
    ]
    private static let mediaWords: Set<String> = ["video", "videos", "clip", "clips", "footage", "photo", "photos", "audio", "podcast", "movie"]
    private static let mediaVerbs: Set<String> = ["edit", "cut", "trim", "render", "export", "crop", "montage", "retouch", "captions", "subtitles"]
    private static let messageWords: Set<String> = [
        "email", "emails", "mail", "mails", "gmail", "inbox", "reply", "message", "messages", "slack", "whatsapp", "telegram", "imessage",
    ]
    private static let documentWords: Set<String> = [
        "spreadsheet", "excel", "numbers", "document", "word", "docx", "xlsx", "pdf", "slides", "powerpoint", "keynote", "presentation", "sheet", "pages",
    ]
    private static let webWords: Set<String> = [
        "website", "site", "online", "browser", "safari", "chrome", "youtube", "google", "amazon", "book", "booking", "buy", "order", "flight",
        "flights", "hotel", "restaurant", "search", "shop", "com", "www",
    ]
}
