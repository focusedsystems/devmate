import AppKit
import DevMateGit
import SwiftUI

/// The chosen file's whole diff in a floating window, the way Quick Look shows
/// a file: Space opens and closes it, it follows the file chosen in the list,
/// and the list keeps the keyboard so the arrows go on choosing files. Click
/// in it to scroll it from the keyboard.
@MainActor
final class ChangeQuickLook {
    private var panel: ChangeQuickLookPanel?
    private weak var model: ChangesInspectorModel?
    private var notes: [NSObjectProtocol] = []

    private static let frameName = "DevMateChangesQuickLook"
    static let startSize = NSSize(width: 960, height: 720)

    var isShowing: Bool { panel?.isVisible == true }

    func toggle(_ model: ChangesInspectorModel) {
        if isShowing { close() } else if model.selectedFile != nil { show(model) }
    }

    func close() { panel?.close() }

    /// Without showing it, so a test can draw it.
    func makePanel(_ model: ChangesInspectorModel) -> ChangeQuickLookPanel {
        let panel = ChangeQuickLookPanel(contentRect: NSRect(origin: .zero, size: Self.startSize),
                                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = NSSize(width: 420, height: 260)
        let host = NSHostingController(rootView: ChangeQuickLookView(model: model, title: { [weak panel] file in
            panel?.title = file.map { ($0.path as NSString).lastPathComponent } ?? "Changes"
        }, close: { [weak panel] in panel?.close() }))
        // The window keeps the size the person gives it, whatever the diff's width.
        host.sizingOptions = []
        panel.contentViewController = host
        panel.setContentSize(Self.startSize)
        return panel
    }

    private func show(_ model: ChangesInspectorModel) {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let panel = makePanel(model)
        self.panel = panel
        self.model = model
        if !panel.setFrameUsingName(Self.frameName), let area = screen?.visibleFrame {
            panel.setFrame(NSRect(x: area.midX - Self.startSize.width / 2, y: area.midY - Self.startSize.height / 2,
                                  width: Self.startSize.width, height: Self.startSize.height), display: false)
        }
        model.showsWholeDiff = true
        observe(panel)
        panel.orderFront(nil)
    }

    private func observe(_ panel: NSPanel) {
        func on(_ name: Notification.Name, _ object: Any?, _ act: @escaping @MainActor (ChangeQuickLook) -> Void) {
            notes.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        on(NSWindow.willCloseNotification, panel) { $0.closed() }
        on(NSWindow.didBecomeKeyNotification, panel) { $0.model?.setQuickLookActive(true) }
        on(NSWindow.didResignKeyNotification, panel) { $0.model?.setQuickLookActive(false) }
        // Above this app's windows, but never above another app's.
        on(NSApplication.didBecomeActiveNotification, nil) { $0.panel?.level = .floating }
        on(NSApplication.didResignActiveNotification, nil) { $0.panel?.level = .normal }
    }

    private func closed() {
        panel?.saveFrame(usingName: Self.frameName)
        notes.forEach(NotificationCenter.default.removeObserver)
        notes = []
        model?.setQuickLookActive(false)
        model?.showsWholeDiff = false
        panel = nil
    }
}

final class ChangeQuickLookPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘W and ⌘Y close this window. They are taken here because an app's own
    /// ⌘W can mean something else, such as closing the lane behind it.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow, event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
           ["w", "y"].contains(event.charactersIgnoringModifiers?.lowercased()) {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { close() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

struct ChangeQuickLookView: View {
    @ObservedObject var model: ChangesInspectorModel
    let title: (ChangedFile?) -> Void
    let close: () -> Void
    @FocusState private var focus: ChangesInspectorView.Pane?

    var body: some View {
        Group {
            if let file = model.selectedFile {
                ChangeDiffView(model: model, file: file, focus: $focus, close: close)
            } else {
                ContentUnavailableView("No File Chosen", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Choose a file in the Changes list to see its diff."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .defaultFocus($focus, .diff)
        .onChange(of: model.selection, initial: true) { _, _ in title(model.selectedFile) }
    }
}

/// Opens or closes the Quick Look window of the inspector a view is in.
struct ChangeQuickLookAction {
    let toggle: @MainActor () -> Void
    let showing: @MainActor () -> Bool

    init(_ toggle: @escaping @MainActor () -> Void, isShowing: @escaping @MainActor () -> Bool) {
        self.toggle = toggle
        showing = isShowing
    }

    @MainActor var isShowing: Bool { showing() }
    @MainActor func callAsFunction() { toggle() }
}

extension EnvironmentValues {
    @Entry var changeQuickLook: ChangeQuickLookAction?
}
