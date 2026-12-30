import SwiftUI

/// Active input mode separating Screen OCR and Voice Speech Recognition cleanly.
enum TranslationInputMode: String, CaseIterable, Identifiable, Sendable {
    case screen
    case voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screen: return "螢幕辨識"
        case .voice: return "語音辨識"
        }
    }

    var systemImage: String {
        switch self {
        case .screen: return "rectangle.dashed.badge.record"
        case .voice: return "waveform.and.mic"
        }
    }

    var accentColor: Color {
        switch self {
        case .screen: return .blue
        case .voice: return .purple
        }
    }
}

// MARK: - Ambient Chromatic Backdrop (Gives Liquid Glass & Frosted Glass rich light to refract)

struct LiquidGlassBackdrop: View {
    let mode: TranslationInputMode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            (colorScheme == .dark
                ? Color(red: 0.05, green: 0.06, blue: 0.11)
                : Color(red: 0.92, green: 0.95, blue: 0.99))
            .ignoresSafeArea()

            // Top-left luminous orb
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            (mode == .screen ? Color.blue : Color.purple)
                                .opacity(colorScheme == .dark ? 0.42 : 0.28),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 20,
                        endRadius: 240
                    )
                )
                .frame(width: 440, height: 440)
                .offset(x: -140, y: -260)
                .blur(radius: 30)

            // Bottom-right luminous orb
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            (mode == .screen ? Color.cyan : Color.pink)
                                .opacity(colorScheme == .dark ? 0.34 : 0.24),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 240
                    )
                )
                .frame(width: 420, height: 420)
                .offset(x: 150, y: 260)
                .blur(radius: 36)

            // Mid-screen soft glow
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            (mode == .screen ? Color.indigo : Color.teal)
                                .opacity(colorScheme == .dark ? 0.26 : 0.18),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 200
                    )
                )
                .frame(width: 340, height: 340)
                .offset(x: 90, y: -40)
                .blur(radius: 28)
        }
        .animation(.easeInOut(duration: 0.55), value: mode)
        .allowsHitTesting(false)
    }
}

// MARK: - Native iOS 26 / iOS 27 Liquid Glass Container Wrapper

/// Uses Apple's native `GlassEffectContainer` on iOS 26/27+ so nearby interactive glass controls
/// render together and smoothly morph; falls back transparently on iOS 18–25.
struct AdaptiveGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

// MARK: - Reusable Liquid Glass & Frosted Glass View Modifiers

extension View {
    /// Applies a frosted-glass content card surface (`.ultraThinMaterial`) with generous
    /// continuous rounded corners and subtle specular highlight borders.
    func frostedCard(cornerRadius: CGFloat = 28) -> some View {
        self
            .padding(18)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.45),
                                        Color.white.opacity(0.10),
                                        Color.white.opacity(0.22)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 16, x: 0, y: 8)
            }
    }

    /// Applies a soft frosted inner well (e.g. OCR & translation transcript boxes).
    func frostedWell(cornerRadius: CGFloat = 20) -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.thinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
            }
    }

    /// Applies **native iOS 26/27 interactive Liquid Glass** (`glassEffect(.regular.interactive(), in: Capsule())`)
    /// with optional tint, and falls back to frosted capsule styling on iOS 18–25.
    @ViewBuilder
    func interactiveLiquidGlassCapsule(tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            } else {
                self.glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            self.fallbackFrostedSurface(tint: tint, shape: Capsule())
        }
        #else
        self.fallbackFrostedSurface(tint: tint, shape: Capsule())
        #endif
    }

    /// Applies **native iOS 26/27 interactive Liquid Glass** to a Circle control.
    @ViewBuilder
    func interactiveLiquidGlassCircle(tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: Circle())
            } else {
                self.glassEffect(.regular.interactive(), in: Circle())
            }
        } else {
            self.fallbackFrostedSurface(tint: tint, shape: Circle())
        }
        #else
        self.fallbackFrostedSurface(tint: tint, shape: Circle())
        #endif
    }

    /// Applies **native iOS 26/27 interactive Liquid Glass** to a generously rounded interactive card/button.
    @ViewBuilder
    func interactiveLiquidGlassRect(cornerRadius: CGFloat = 24, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                self.glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            self.fallbackFrostedSurface(tint: tint, shape: shape)
        }
        #else
        self.fallbackFrostedSurface(tint: tint, shape: shape)
        #endif
    }

    /// Attaches a Liquid Glass morphing identity (`glassEffectID`) on iOS 26/27+.
    @ViewBuilder
    func adaptiveGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }

    private func fallbackFrostedSurface<S: InsettableShape>(tint: Color?, shape: S) -> some View {
        self.background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                if let tint {
                    shape.fill(tint.opacity(0.28))
                }
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.5), Color.white.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
        }
    }
}
