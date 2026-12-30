import SwiftUI

/// Active input mode separating Screen Translation and Voice Translation cleanly.
enum TranslationInputMode: String, CaseIterable, Identifiable, Sendable {
    case screen
    case voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screen: return "螢幕翻譯"
        case .voice: return "語音翻譯"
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

// MARK: - Ambient Chromatic Backdrop (Strictly Bounded to Screen — Never Expands Layout Width)

struct LiquidGlassBackdrop: View {
    let mode: TranslationInputMode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Using GeometryReader ensures the backdrop's proposed size NEVER grows wider
        // than the actual iPhone screen, preventing horizontal clipping on all iPhone sizes.
        GeometryReader { geo in
            ZStack {
                (colorScheme == .dark
                    ? Color(red: 0.05, green: 0.06, blue: 0.11)
                    : Color(red: 0.92, green: 0.95, blue: 0.99))

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (mode == .screen ? Color.blue : Color.purple)
                                    .opacity(colorScheme == .dark ? 0.42 : 0.28),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 16,
                            endRadius: geo.size.width * 0.58
                        )
                    )
                    .frame(width: geo.size.width * 1.1, height: geo.size.width * 1.1)
                    .position(x: geo.size.width * 0.15, y: geo.size.height * 0.12)
                    .blur(radius: 26)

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
                            endRadius: geo.size.width * 0.55
                        )
                    )
                    .frame(width: geo.size.width * 1.0, height: geo.size.width * 1.0)
                    .position(x: geo.size.width * 0.88, y: geo.size.height * 0.78)
                    .blur(radius: 30)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (mode == .screen ? Color.indigo : Color.teal)
                                    .opacity(colorScheme == .dark ? 0.24 : 0.16),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 10,
                            endRadius: geo.size.width * 0.45
                        )
                    )
                    .frame(width: geo.size.width * 0.85, height: geo.size.width * 0.85)
                    .position(x: geo.size.width * 0.76, y: geo.size.height * 0.38)
                    .blur(radius: 24)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.5), value: mode)
        .allowsHitTesting(false)
    }
}

// MARK: - Native iOS 26 / iOS 27 Liquid Glass Container Wrapper

/// Uses Apple's native `GlassEffectContainer` on iOS 26/27+ so nearby interactive glass controls
/// render together and smoothly morph; falls back transparently on iOS 18–25.
struct AdaptiveGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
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
    /// Applies a compact frosted-glass content card surface (`.ultraThinMaterial`) with generous
    /// continuous rounded corners and subtle specular highlight borders.
    func frostedCard(cornerRadius: CGFloat = 24) -> some View {
        self
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.42),
                                        Color.white.opacity(0.08),
                                        Color.white.opacity(0.20)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 6)
            }
    }

    /// Applies a soft frosted inner well (e.g. transcript boxes and resize slider tray).
    func frostedWell(cornerRadius: CGFloat = 18) -> some View {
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
