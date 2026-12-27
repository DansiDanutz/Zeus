import Foundation
import ZeusCore

/// How a professional works in the coding and video tools people use. A guide is only sent while its tool is
/// in front or named in the request. Shortcuts come from the tool's own key list, menus or documentation; for
/// a tool whose list could not be read, the guide says to take them from its menus, which Zeus reads live.
enum AppGuides {
    enum Craft { case coding, video }

    struct Guide {
        let name: String
        let craft: Craft
        /// How the bundle identifier begins; some makers add the year.
        var bundleIDs: Set<String> = []
        /// Command-line tools: a word in the title of the Terminal window.
        var command: String?
        /// Words in a request that mean this tool.
        let spoken: [String]
        let text: String
    }

    static let maxGuides = 2
    static let maxCharacters = 1_900

    static let codingHabits = """
    Working with coding agents: give one clear task with goal, files, limits and how to check it. Read what the agent asks and answer only within the user's request. \
    A running agent shows a stop button or timer: let it work, wait and look again; never type into, stop or close another task's session. \
    Done means its checks ran and passed: open the diff, read the test result, and report failures as they are. Commit, push, merge or deploy only when the user asked for it.
    """

    static let videoHabits = """
    Editing: work on a copy or a new sequence, never change source files. Order: import, rough cut, trims, sound, titles, colour, export. Click the timeline before editing keys, \
    since keys act on the panel in focus; put the playhead first, then cut. Play the changed part to check it. Export only at the end, then confirm the finished file exists with the right length. \
    Long exports: wait, do not start a second one.
    """

    static let all: [Guide] = [
        Guide(name: "T3 Code", craft: .coding, bundleIDs: ["com.t3tools.t3code", "com.danslab.t3-paired-desktop"], spoken: ["t3 code", "t3code", "t3"], text: """
        T3 Code runs coding agents in threads per project. cmd+n new thread, cmd+k command palette, cmd+p open file, cmd+shift+f search project, cmd+shift+m model, cmd+shift+e effort, \
        cmd+shift+a mode, cmd+shift+x workspace, cmd+shift+g branch, cmd+d diff, cmd+j terminal, cmd+shift+j preview, cmd+b sidebar, cmd+f find in thread, ctrl+tab / cmd+1..9 other thread, cmd+o open in editor. \
        Return sends. Escape STOPS the running agent: never press it unless asked to stop. For a new task start a new thread instead of writing into a running one.
        """),
        Guide(name: "Claude", craft: .coding, bundleIDs: ["com.anthropic.claudefordesktop"], spoken: ["claude desktop", "claude app"], text: """
        Claude desktop has Claude (chat) and Code (coding sessions), menu Go. cmd+n new session, cmd+k command palette, cmd+shift+k search, cmd+shift+d changes, cmd+shift+f files, cmd+shift+b browser, \
        cmd+j terminal, cmd+; side chat, cmd+shift+[ and ] other session, cmd+shift+j next session waiting for an answer, cmd+shift+o open a project folder.
        """),
        Guide(name: "ChatGPT and Codex", craft: .coding, bundleIDs: ["com.openai.codex"], spoken: ["codex app", "chatgpt"], text: """
        This app holds ChatGPT chats and Codex tasks. cmd+n new chat, cmd+o open a project folder, ctrl+` terminal, cmd+shift+s sidebar, cmd+f find, cmd+t browser tab, cmd+opt+[ and ] other item in the sidebar.
        """),
        Guide(name: "Claude Code", craft: .coding, command: "claude", spoken: ["claude code"], text: """
        Claude Code in a terminal: start with claude in the project folder. Return sends (queued while it works), ctrl+j new line, @ names a file, ! runs a shell command, shift+tab changes the mode (plan, accept edits), \
        /diff shows changes, /model, /clear new session, /resume old session. Escape interrupts it: only when asked.
        """),
        Guide(name: "Codex CLI", craft: .coding, command: "codex", spoken: ["codex"], text: """
        Codex in a terminal: start with codex in the project folder, codex resume goes on with an old session. /review checks changes, /diff, /plan, /model, /permissions, /new, /status; ? lists its keys.
        """),
        Guide(name: "Gemini CLI", craft: .coding, command: "gemini", spoken: ["gemini cli"], text: """
        Gemini CLI: Return sends, ctrl+j new line, shift+tab changes the approval mode, ! on an empty prompt runs shell commands, ? on an empty prompt lists the keys. ctrl+c cancels the running request: only when asked.
        """),
        Guide(name: "opencode", craft: .coding, command: "opencode", spoken: ["opencode", "open code"], text: """
        opencode: Return sends, ctrl+j new line, @ adds a file, shift+tab changes the agent, ctrl+p command palette, /new, /sessions, /models. While it works Return steers it; Escape interrupts it: only when asked.
        """),
        Guide(name: "Antigravity CLI", craft: .coding, command: "agy", spoken: ["antigravity cli", "agy"], text: """
        Antigravity CLI (agy): Return sends, ctrl+j new line, shift+tab changes the mode, /diff, /model, /new, /resume. Escape halts the turn: only when asked.
        """),
        Guide(name: "VS Code family", craft: .coding,
              bundleIDs: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.google.antigravity-ide", "com.google.antigravity", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.vscodium"],
              spoken: ["vs code", "vscode", "visual studio code", "antigravity", "cursor app", "cursor editor", "windsurf"], text: """
        VS Code and the editors built on it (Antigravity, Cursor, Windsurf). cmd+shift+p command palette: type a command's name when no key is known. cmd+p open file, cmd+shift+f find in files, ctrl+` terminal, cmd+shift+b build, f5 debug, \
        ctrl+f5 run. The agent panel differs per editor: find it through the palette. A dot on a file's tab means unsaved: cmd+s.
        """),
        Guide(name: "ZCode", craft: .coding, bundleIDs: ["dev.zcode.app"], spoken: ["zcode"], text: "ZCode is a coding agent app. Take its commands and shortcuts from its menus below."),
        Guide(name: "Xcode", craft: .coding, bundleIDs: ["com.apple.dt.Xcode"], spoken: ["xcode"], text: """
        Xcode: check scheme and device at the top before building. Take Build, Run, Test and Stop from the Product menu below. Errors are in the Issue navigator, output in the debug area. Wait until the status at the top says it finished.
        """),
        Guide(name: "Final Cut Pro", craft: .video, bundleIDs: ["com.apple.FinalCut", "com.apple.FinalCutApp"], spoken: ["final cut"], text: """
        Final Cut Pro: cmd+i import, space play, cmd+b cut at the playhead, opt+[ and opt+] trim start or end to the playhead, i and o set a range, ctrl+t basic title, shift+z whole timeline, cmd+e share. It saves by itself.
        """),
        Guide(name: "iMovie", craft: .video, bundleIDs: ["com.apple.iMovieApp"], spoken: ["imovie"], text: """
        iMovie: cmd+i import, space play, cmd+b split at the playhead, opt+/ trim to the selected range, delete removes the selection. Export through File > Share. It saves by itself.
        """),
        Guide(name: "DaVinci Resolve", craft: .video, bundleIDs: ["com.blackmagic-design.DaVinciResolve", "com.blackmagic-design.DaVinciResolveLite"], spoken: ["davinci", "open resolve", "in resolve", "use resolve", "with resolve", "resolve studio", "start resolve", "launch resolve", "into resolve", "from resolve", "to resolve and export"], text: """
        DaVinci Resolve has pages at the bottom: Media (import), Cut and Edit (timeline), Fusion (effects), Color, Fairlight (sound), Deliver (export: choose a preset, name and folder, add to the render queue, then render). Take the keys from the menus below.
        """),
        Guide(name: "Premiere Pro", craft: .video, bundleIDs: ["com.adobe.PremierePro"], spoken: ["premiere"], text: """
        Premiere Pro: import into the Project panel, drag clips to a sequence, edit in the Timeline, export from the File menu or the Export tab. Take the keys from the menus below.
        """),
        Guide(name: "After Effects", craft: .video, bundleIDs: ["com.adobe.AfterEffects"], spoken: ["after effects"], text: """
        After Effects: work in a composition; layers and keyframes are in the Timeline panel, effects in Effect Controls. Export by adding the composition to the Render Queue, then Render. Take the keys from the menus below.
        """),
        Guide(name: "CapCut", craft: .video, bundleIDs: ["com.lemon.lvoverseas", "com.lveditor.draft"], spoken: ["capcut"], text: """
        CapCut: open or create a project, import media, add it to the timeline, cut at the playhead, then Export at the top right. Watch for Pro features that ask for payment: never buy. Take the keys from the menus below.
        """),
        Guide(name: "Blender", craft: .video, bundleIDs: ["org.blenderfoundation.blender"], spoken: ["blender"], text: """
        Blender: keys act on the area under the pointer, so move there first; f3 searches any command. ctrl+s save, ctrl+z undo, f12 render picture, ctrl+f12 render animation. \
        Video editing (Sequencer): k cut at the playhead, x delete, shift+x delete and close the gap, shift+d duplicate, g move, home shows all. Set folder and format in Output Properties before rendering.
        """),
        Guide(name: "ffmpeg", craft: .video, command: "ffmpeg", spoken: ["ffmpeg"], text: """
        ffmpeg in a terminal: look at the source with ffprobe first, write to a new file name, never over the source (-n refuses to overwrite). Check the result's length and streams with ffprobe.
        """),
    ]

    static func guides(bundleID: String, windowTitle: String, request: String) -> [Guide] {
        let title = words(windowTitle), asked = " " + words(request).joined(separator: " ") + " "
        let isTerminal = SafetyGate.isTerminalApp(bundleID)
        let inFront = all.filter { guide in
            guide.bundleIDs.contains { bundleID.lowercased().hasPrefix($0.lowercased()) }
                || (isTerminal && guide.command.map(title.contains) == true)
        }
        // "Resolve" with a capital inside a sentence is the program; "resolve the merge conflict" is not.
        let namesResolve = request.contains(/[\p{Ll}\d,;]\s+Resolve\b(?!\s+(?:Conflict|Issue|Comment|Thread|Conversation|All)s?\b)/)
        let named = all.filter { guide in guide.spoken.contains { asked.contains(" \($0) ") } || (namesResolve && guide.name == "DaVinci Resolve") }
            // "Claude Code" and "codex app" say more than "codex".
            .filter { guide in !(guide.command == "codex" && asked.contains(" codex app ")) }
        return Array((inFront + named.filter { guide in !inFront.contains { $0.name == guide.name } }).prefix(maxGuides))
    }

    static func section(bundleID: String, windowTitle: String, request: String) -> String? {
        let chosen = guides(bundleID: bundleID, windowTitle: windowTitle, request: request)
        guard !chosen.isEmpty else { return nil }
        let habits = [(Craft.coding, codingHabits), (.video, videoHabits)].filter { craft, _ in chosen.contains { $0.craft == craft } }.map(\.1)
        return (["[HOW TO WORK IN THESE TOOLS] Default keys; the user's own may differ."] + chosen.map { "\($0.name): \($0.text)" } + habits).joined(separator: "\n")
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
