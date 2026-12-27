import Foundation

/// Google's start page opens an "Untitled" file with a start window over it, which costs many steps to get past.
enum NewWebDocument {
    static func hint(for goal: String) -> String? {
        let text = goal.lowercased()
        guard text.contains(/\b(?:new|make|create|start|write|blank)\b/), let kind = kinds.first(where: { text.contains($0.name) }) else { return nil }
        return "To make a new file in \(kind.name.capitalized), open https://docs.google.com/\(kind.path)/create?title=NAME with the wanted name (spaces as %20), once. "
            + "Then look that the name is right. Close a start window such as \"Let's start creating\" with its ×. "
            + "The name and the menus of the page are below the browser's address bar, so do not click in the top row."
            + (kind.path == "presentation" ? " For the colour of a slide, press Escape until nothing is selected, then use \"Background\" in the toolbar of the page." : "")
    }

    private static let kinds = [
        (name: "google slides", path: "presentation"), (name: "google docs", path: "document"), (name: "google sheets", path: "spreadsheets"),
    ]
}
