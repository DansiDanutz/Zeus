import Foundation
import ZeusCore

/// A new document becomes a file only when the person asked for one. The AI saved "write a note" into whatever folder was used last.
enum SaveRequest {
    static func isAsked(in request: String) -> Bool {
        request.contains(/\b(?:sav(?:e|ed|es|ing)|salv\w*|speicher\w*|enregistr\w*|guard[ae]\w*|files?|fi[sș]ier\w*|export\w*|stor(?:e|ed|ing)|keep|folders?|directory|desktop|downloads?|documents\s+folder|icloud|disk|drive|named?|call(?:ed)?|titled|pdf|csv|txt|rtf|docx?|json|markdown)\b/.ignoresCase())
            || request.contains(/\.[A-Za-z][A-Za-z0-9]{1,5}\b|~\/|\/\w+\//)
    }

    /// Whether this would turn a new, unnamed document into a file.
    static func makesAFile(_ action: DesktopAction, windowTitle: String) -> Bool {
        guard windowTitle.contains(/^\W*(?:Untitled|Unsaved|Ohne Titel|Unbenannt|F[aă]r[aă] titlu|Sans titre|Sin t[ií]tulo|Senza titolo)\b/.ignoresCase()) else { return false }
        switch action {
        case let .hotkey(keys):
            let names = Set(keys.map(ShortcutNormalizer.normalizeKeyName))
            return names == ["cmd", "s"] || names == ["cmd", "shift", "s"]
        case let .menu(path): return path.contains(/^\s*File\s*>\s*Save\b/.ignoresCase())
        default: return false
        }
    }

    static let hint = "Nobody asked for a file, so nothing was saved. Leave the new document open as it is; when the rest is done, call done. Do not save it another way."
}
