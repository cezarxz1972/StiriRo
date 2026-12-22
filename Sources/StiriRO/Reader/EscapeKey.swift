import AppKit
import SwiftUI

/// Esc for a page that has no focused control: SwiftUI's `onExitCommand` only fires once something
/// inside the view holds the focus, which is rarely true right after a card is clicked.
/// Text fields keep their own Esc (clear the search, close the find bar).
private struct EscapeKeyModifier: ViewModifier {
    /// true when the key was used; false lets it through (leave full screen, close a sheet).
    let action: @MainActor () -> Bool
    private let monitor = State<Any?>(initialValue: nil)

    init(action: @escaping @MainActor () -> Bool) { self.action = action }

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor.wrappedValue == nil else { return }
                monitor.wrappedValue = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                          let window = event.window, window === NSApp.mainWindow, window.attachedSheet == nil,
                          !(window.firstResponder is NSText) else { return event }
                    return action() ? nil : event
                }
            }
            .onDisappear {
                if let token = monitor.wrappedValue { NSEvent.removeMonitor(token) }
                monitor.wrappedValue = nil
            }
    }
}

extension View {
    func onEscapeKey(_ action: @escaping @MainActor () -> Bool) -> some View {
        modifier(EscapeKeyModifier(action: action))
    }
}
