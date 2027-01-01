import AppKit
import SwiftUI
struct Rows: View {
    let mode: Int
    private let folded = State<Set<Int>>(initialValue: [])
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        ScrollView { VStack(spacing: 0) {
            section(1); section(2)
        }.animation(mode == 1 ? .easeInOut(duration: 0.25) : nil, value: folded.wrappedValue) }
        .onAppear { print("mode", mode, "reduceMotion", reduce)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                print("fold at", Date.now.timeIntervalSince1970)
                if mode == 1 { folded.wrappedValue.formSymmetricDifference([1]) } else {
                withAnimation(.easeInOut(duration: 0.25)) { folded.wrappedValue.formSymmetricDifference([1]) } }
            } }
    }
    func section(_ n: Int) -> some View {
        let f = folded.wrappedValue.contains(n)
        return VStack(spacing: 0) {
            Text("h\(n)").frame(height: 40).modifier(Spy(on: n == 2))
            VStack(spacing: 0) { Color.red.frame(height: 40); Color.blue.frame(height: 40) }
                .frame(height: f ? 0 : 80, alignment: .bottom).clipped()
        }
    }
}
struct Spy: ViewModifier { let on: Bool
    func body(content: Content) -> some View { content.onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { if on { print("y", Int($0), Date.now.timeIntervalSince1970) } } } }
@main struct A { @MainActor static func main() {
    setvbuf(stdout, nil, _IOLBF, 0)
    let app = NSApplication.shared; app.setActivationPolicy(.regular)
    var ws: [NSWindow] = []
    for m in 0...1 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(m) * 3) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: Rows(mode: m)); w.makeKeyAndOrderFront(nil); ws.append(w) } }
    DispatchQueue.main.asyncAfter(deadline: .now() + 7) { exit(0) }
    app.run()
} }
