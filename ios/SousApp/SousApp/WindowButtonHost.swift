import SwiftUI
import UIKit

// MARK: - Keyboard Prewarm

/// A zero-footprint UITextField kept in the view hierarchy while the recipe canvas is visible.
/// Toggling `shouldPrewarm` to true calls becomeFirstResponder() immediately. The sheet is
/// opened in the same runloop frame so both animations kick off simultaneously. The chat
/// input's @FocusState steals first responder on sheet appear — no explicit resign needed.
struct KeyboardPrewarmField: UIViewRepresentable {
    @Binding var shouldPrewarm: Bool

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.tintColor = .clear
        field.textColor = .clear
        field.backgroundColor = .clear
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.inputAssistantItem.leadingBarButtonGroups = []
        field.inputAssistantItem.trailingBarButtonGroups = []
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        guard shouldPrewarm else { return }
        uiView.becomeFirstResponder()
        shouldPrewarm = false
    }
}

// MARK: - BottomZoneView

/// The persistent bottom bar rendered as .overlay(alignment: .bottom) in ContentView.
///
/// Structure (top → bottom):
///   1. Active timer banners — zero or more rows, stacked downward; new banners add above
///   2. SousRule
///   3. Talk to Sous button
///   4. Chevron affordance hint
///
/// The Talk to Sous button is always the last item in the VStack, so its screen position
/// is determined by the bottom of the overlay — it never moves regardless of banner count.
///
/// ContentView measures this view's footprint via onHeightChange and hands it to
/// RecipeCanvasView, which reserves that much scroll space (`.contentMargins`) so the
/// last rows are never hidden behind the bar. The footprint is everything the bar
/// *paints* — it includes the strip under the home indicator, not just the part above
/// it. Measuring only the part above is what hid the Reset buttons by ~34pt (2026-11-10).
///
/// The bar is a two-way handle, and the two directions go to different places.
/// **Up** is ThumbDrop (a root-level ThumbDropOverlay on the window, covering the
/// bottom 15% of the screen) and opens chat, which slides up from the bottom.
/// **Down** belongs to the window shade: a `ShadePullInstaller` mounted beside this
/// view brings the shade down over the canvas, with the burgundy RECIPES hem
/// appearing at the top as the affordance and this bar following the thumb.
struct BottomZoneView: View {
    var timerManager: StepTimerManager
    var onOpenChat: () -> Void
    var onOpenVoiceMode: () -> Void = {}
    var onPrewarmKeyboard: () -> Void = {}
    var onTimerBannerTap: (UUID) -> Void
    var onHeightChange: (CGFloat) -> Void
    var isEnabled: Bool = true
    /// Voice mode is hidden during the free trial and in soft wall (see BillingGate).
    var voiceEnabled: Bool = true
    /// How far the bar has been dragged down by the window shade's pull. Owned by
    /// ContentView, because the gesture that drives it is the shade's, not this
    /// view's — the bar follows the thumb while the shade comes down from the top.
    var pullOffset: CGFloat = 0

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if !timerManager.activeSessions.isEmpty {
                TimerBannerStack(timerManager: timerManager, onTapBanner: onTimerBannerTap)
                    .allowsHitTesting(true)
            }
            SousBottomBar(
                voiceEnabled: voiceEnabled,
                onTalk: {
                    onPrewarmKeyboard()
                    onOpenChat()
                },
                onVoice: onOpenVoiceMode
            )
            .offset(y: dragOffset + pullOffset)
            .zIndex(1)
            // ThumbDrop affordance hint
            Image(systemName: "chevron.down")
                .font(.sousIcon(.small, weight: .light))
                .foregroundStyle(Color.sousMuted)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
                .background(Color.sousBackground)
                .allowsHitTesting(false)
        }
        .background(Color.sousBackground.ignoresSafeArea(edges: .bottom))
        // Report the bar's full footprint to ContentView, which sizes the canvas's bottom
        // scroll margin from it. The canvas ignores the bottom safe area and this bar's
        // background paints under the home indicator, so the measurement has to extend
        // into that strip too — a plain GeometryReader stops at the safe-area edge and
        // under-reports by the indicator's height (~34pt on Face ID iPhones).
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { onHeightChange(geo.size.height) }
                    .onChange(of: geo.size.height) { _, h in onHeightChange(h) }
            }
            .ignoresSafeArea(edges: .bottom)
        )
        // Root-level ThumbDrop zone for the bottom bar. Only the upward direction
        // now: swipe up and chat comes up from the bottom, which is where chat
        // lives. Downward is the window shade's — pull the bar down and the shade
        // comes down over the canvas — so ThumbDrop does not track it at all, and
        // the two gestures never run their haptic ramps over each other.
        .background {
            ThumbDropOverlay(
                isActive: isEnabled,
                tracksDownward: false,
                onOffsetChanged: { dragOffset = $0 },
                onCommit: {},
                onCancel: {
                    withAnimation(SousMotion.gestureSpringBack.animation) {
                        dragOffset = 0
                    }
                },
                onUpwardCommit: {
                    SousHaptics.play(.commit)
                    onOpenChat()
                }
            )
        }
    }
}
