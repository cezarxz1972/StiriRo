import StiriCore
import SwiftUI

/// Elevated rounded card with a hairline border, instant press feedback, hover lift and
/// click-to-open. Motion uses critically damped springs, falling back to a cross-fade under
/// Reduce Motion; borders strengthen under Increase Contrast.
struct CardContainer: ViewModifier {
    let article: Article
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let isHoveredState = State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { isHoveredState.wrappedValue }
        nonmutating set { isHoveredState.wrappedValue = newValue }
    }
    private let isPressedState = State<Bool>(initialValue: false)
    private var isPressed: Bool {
        get { isPressedState.wrappedValue }
        nonmutating set { isPressedState.wrappedValue = newValue }
    }

    /// Movement allowed before a press counts as "dragged away" and is cancelled.
    private static let pressHysteresis: Double = 10

    func body(content: Content) -> some View {
        content
            .clipShape(.rect(cornerRadius: Theme.cornerRadius))
            // Flat surface + hairline border: no `.shadow`, which would force an offscreen
            // compositing pass per card on every scroll frame. Hover is a cheap tint instead.
            .background {
                RoundedRectangle(cornerRadius: Theme.cornerRadius)
                    .fill(Theme.card)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cornerRadius)
                    .strokeBorder(contrast == .increased ? Color.primary.opacity(0.35) : Theme.cardBorder, lineWidth: 1)
            }
            .scaleEffect(scale)
            .brightness(isPressed ? -0.03 : (isHovered ? 0.01 : 0))
            .animation(isPressed ? Motion.press(reduceMotion: reduceMotion) : Motion.standard(reduceMotion: reduceMotion), value: isPressed)
            .animation(Motion.standard(reduceMotion: reduceMotion), value: isHovered)
            .contentShape(.rect(cornerRadius: Theme.cornerRadius))
            .onHover { isHovered = $0 }
            // Feedback on mouse-down (not on release), cancelled when the pointer drags away.
            // One gesture handles both press and click: a separate tap recognizer next to a
            // zero-distance drag never fires on macOS, so the click is committed here.
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isPressed = Self.isWithinHysteresis(value.translation)
                    }
                    .onEnded { value in
                        isPressed = false
                        if Self.isWithinHysteresis(value.translation) { model.open(article) }
                    }
            )
            .contextMenu { StoryMenuItems(article: article) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.open(article) }
    }

    private static func isWithinHysteresis(_ translation: CGSize) -> Bool {
        hypot(translation.width, translation.height) < pressHysteresis
    }

    private var scale: Double {
        if reduceMotion { return 1 }
        if isPressed { return 0.98 }
        return isHovered ? 1.008 : 1
    }
}

extension View {
    func storyCard(_ article: Article) -> some View {
        modifier(CardContainer(article: article))
    }
}
