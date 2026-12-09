import AppKit
import DevMateCore
import SwiftUI

/// Hands a `DevAgentContext` to the app's agent session. The app pastes the
/// text into the session's input and never presses Return, so the person
/// reads it first and adds their own request.
public typealias DevAgentSend = @MainActor ([DevAgentContext]) -> Void

enum DevAgentPasteboard {
    @MainActor static func copy(_ contexts: [DevAgentContext]) {
        guard !contexts.isEmpty else { return }
        let item = NSPasteboardItem()
        item.setString(DevAgentContext.text(contexts), forType: .string)
        if contexts.count == 1, let link = contexts[0].url, let url = URL(string: link) {
            item.setString(url.absoluteString, forType: .URL)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
}

/// "Send to Agent" and "Copy for Agent", for a row's context menu. Shown only
/// when the app has an agent session to send to.
struct DevAgentMenuItems: View {
    let contexts: [DevAgentContext]
    let send: DevAgentSend?

    init(_ context: DevAgentContext, send: DevAgentSend?) {
        contexts = [context]
        self.send = send
    }

    var body: some View {
        if let send {
            Divider()
            Button {
                send(contexts)
            } label: {
                Label("Send to Agent", systemImage: "arrow.down.to.line")
            }
            Button {
                DevAgentPasteboard.copy(contexts)
            } label: {
                Label("Copy for Agent", systemImage: "sparkles")
            }
        }
    }
}

/// The detail-view button: a click sends to the agent session, the menu also
/// copies. Shown only when the app has an agent session to send to.
struct DevAgentButton: View {
    let context: DevAgentContext?
    let send: DevAgentSend?

    var body: some View {
        if let send {
            Menu {
                Button("Send to Agent") { if let context { send([context]) } }
                Button("Copy for Agent") { if let context { DevAgentPasteboard.copy([context]) } }
            } label: {
                Label("Agent", systemImage: "sparkles")
            } primaryAction: {
                if let context { send([context]) }
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(context == nil)
            .help("Send to the agent session, pasted for you to read and send")
            .accessibilityLabel("Agent")
        }
    }
}
