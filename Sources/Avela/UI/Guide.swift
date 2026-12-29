import SwiftUI

/// What people can say, by example. It opens once after the first setup, from the menu,
/// and when somebody asks what Avela can do.
struct Guide: View {
    struct Part: Identifiable {
        let id: String, say: [String]
        var note: String?
    }
    static let parts = [
        Part(id: "At once", say: ["Scroll down", "New tab", "Click", "Again", "Split screen", "Move this to the other screen"]),
        Part(id: "Bigger jobs", say: ["Find Sam’s last email and draft a reply", "Turn this page into a checklist"], note: "It asks before it pays or deletes, and before it sends something you didn’t tell it to send, when it recognizes the step. Press Tab for yes."),
        Part(id: "While it works", say: ["Then open my calendar", "No, the other tab"], note: "What belongs to the task is worked in. Anything else comes after it."),
        Part(id: "Claude Code chats", say: ["Copy the essay from my Claude chat and paste it here", "Ask my essay chat for a shorter ending", "Start a new Claude chat about my trip"], note: "Turn this on in the settings first."),
        Part(id: "Undo and memory", say: ["Undo that", "Remember that Sam means Sam Ortiz", "What do you remember?"]),
        Part(id: "Avela itself", say: ["Open your settings", "Stop", "Turn yourself off"], note: "Escape stops it too."),
    ]
    let shortcut: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text("What you can say").font(.system(size: 24, weight: .bold))
                Text("Press \(shortcut) and talk.").foregroundStyle(.white.opacity(0.75))
            }
            ForEach(Self.parts) { part in
                VStack(alignment: .leading, spacing: 5) {
                    Text(part.id).fontWeight(.semibold)
                    Text(part.say.map { "“\($0)”" }.joined(separator: "  ")).lineSpacing(3).foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
                    if let note = part.note { Text(note).font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .windowMargins()
    }
    /// “What can you do?”, said to Avela and not about something on the screen.
    nonisolated static func wanted(_ words: String) -> Bool {
        var said = Session.bare(words)
        for extra in ["hey avela ", "avela ", "so ", "uh ", "okay ", "ok "] where said.hasPrefix(extra) { said = String(said.dropFirst(extra.count)) }
        return ["what can you do", "what can i say", "what can i ask", "what can i ask you", "what do you do", "what are you able to do", "show me what you can do", "help", "what else can you do", "what can you help with"].contains(said)
    }
}
