import AppKit
import SwiftUI

// MARK: - Design Tokens & Springs

enum DesignTokens {
    static let quickSpring: Animation = .spring(response: 0.20, dampingFraction: 0.88)
    static let smoothSpring: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    static let bouncySpring: Animation = .spring(response: 0.30, dampingFraction: 0.82)

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let cardFill = adaptive(
        dark: NSColor.white.withAlphaComponent(0.065),
        light: NSColor.black.withAlphaComponent(0.04)
    )
    static let cardElevatedFill = adaptive(
        dark: NSColor.white.withAlphaComponent(0.10),
        light: NSColor.white.withAlphaComponent(0.82)
    )
    static let cardHoverFill = adaptive(
        dark: NSColor.white.withAlphaComponent(0.13),
        light: NSColor.black.withAlphaComponent(0.075)
    )
    static let cardBorder = adaptive(
        dark: NSColor.white.withAlphaComponent(0.12),
        light: NSColor.black.withAlphaComponent(0.10)
    )
    static let cardHoverBorder = adaptive(
        dark: NSColor.white.withAlphaComponent(0.26),
        light: NSColor.black.withAlphaComponent(0.20)
    )
    static let controlFill = adaptive(
        dark: NSColor.white.withAlphaComponent(0.09),
        light: NSColor.black.withAlphaComponent(0.065)
    )
    static let controlHoverFill = adaptive(
        dark: NSColor.white.withAlphaComponent(0.16),
        light: NSColor.black.withAlphaComponent(0.115)
    )
    static let subtleDivider = adaptive(
        dark: NSColor.white.withAlphaComponent(0.10),
        light: NSColor.black.withAlphaComponent(0.09)
    )
    static let panelTopBorder = adaptive(
        dark: NSColor.white.withAlphaComponent(0.24),
        light: NSColor.white.withAlphaComponent(0.90)
    )
    static let panelBottomBorder = adaptive(
        dark: NSColor.white.withAlphaComponent(0.07),
        light: NSColor.black.withAlphaComponent(0.12)
    )
    static let floatingTintFill = adaptive(
        dark: NSColor(calibratedRed: 0.09, green: 0.095, blue: 0.115, alpha: 0.78),
        light: NSColor(calibratedRed: 0.965, green: 0.97, blue: 0.985, alpha: 0.88)
    )
    static let floatingOuterStroke = adaptive(
        dark: NSColor.black.withAlphaComponent(0.45),
        light: NSColor.black.withAlphaComponent(0.14)
    )
    static let floatingSecondaryText = adaptive(
        dark: NSColor.white.withAlphaComponent(0.68),
        light: NSColor.black.withAlphaComponent(0.60)
    )
    static let floatingMutedText = adaptive(
        dark: NSColor.white.withAlphaComponent(0.52),
        light: NSColor.black.withAlphaComponent(0.48)
    )
    static let peekHandleIdleFill = adaptive(
        dark: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.62),
        light: NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.16, alpha: 0.52)
    )
    static let peekHandleHoverFill = adaptive(
        dark: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.90),
        light: NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.14, alpha: 0.88)
    )
    static let emerald = Color(red: 0.18, green: 0.78, blue: 0.45)

    static let specularGradient = LinearGradient(
        colors: [
            Color.white.opacity(0.24),
            Color.white.opacity(0.08),
            Color.white.opacity(0.02)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    static let subtleBorder = cardBorder
    static let surfaceBackground = Color(NSColor.controlBackgroundColor).opacity(0.6)
}

// MARK: - Tactile Button Style

struct TactileButtonStyle: ButtonStyle {
    var isProminent: Bool = false
    var cornerRadius: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        TactileButtonWrapper(isPressed: configuration.isPressed) {
            configuration.label
        }
    }
}

private struct TactileButtonWrapper<Content: View>: View {
    let isPressed: Bool
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .brightness(isHovered && isEnabled ? 0.05 : 0)
            .scaleEffect(isPressed && !reduceMotion ? 0.965 : 1.0)
            .opacity(isPressed ? 0.88 : (isEnabled ? 1.0 : 0.48))
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isPressed)
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

extension ButtonStyle where Self == TactileButtonStyle {
    static var tactile: TactileButtonStyle { TactileButtonStyle() }
    static func tactile(isProminent: Bool = false, cornerRadius: CGFloat = 8) -> TactileButtonStyle {
        TactileButtonStyle(isProminent: isProminent, cornerRadius: cornerRadius)
    }
}

// MARK: - Soft Surface Button Style

enum SoftButtonSize {
    case mini
    case small
    case regular

    var font: Font {
        switch self {
        case .mini: return .system(size: 10, weight: .medium)
        case .small: return .system(size: 11, weight: .medium)
        case .regular: return .system(size: 12, weight: .semibold)
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .mini: return 7
        case .small: return 10
        case .regular: return 13
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .mini: return 3.5
        case .small: return 5
        case .regular: return 6.5
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .mini: return 6
        case .small: return 7.5
        case .regular: return 8.5
        }
    }
}

struct SoftSurfaceButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color = .accentColor
    var size: SoftButtonSize = .small
    var fullWidth: Bool = false
    var destructive: Bool = false
    var allowsMultiline: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        SoftSurfaceButtonWrapper(
            isPressed: configuration.isPressed,
            prominent: prominent,
            tint: tint,
            size: size,
            fullWidth: fullWidth,
            destructive: destructive,
            allowsMultiline: allowsMultiline
        ) {
            configuration.label
        }
    }
}

private struct SoftSurfaceButtonWrapper<Content: View>: View {
    let isPressed: Bool
    let prominent: Bool
    let tint: Color
    let size: SoftButtonSize
    let fullWidth: Bool
    let destructive: Bool
    let allowsMultiline: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .font(size.font)
            .lineLimit(allowsMultiline ? 2 : 1)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .foregroundStyle(foregroundColor)
            .background {
                if prominent {
                    RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [tint, tint.opacity(0.84)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                } else {
                    RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                        .fill(standardFill)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            }
            .shadow(
                color: prominent && isEnabled ? tint.opacity(isHovered ? 0.38 : 0.24) : .clear,
                radius: isHovered ? 5 : 3,
                y: 1
            )
            .brightness(prominent && isHovered && isEnabled ? 0.06 : 0)
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(isPressed ? 0.90 : (isEnabled ? 1.0 : 0.48))
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isPressed)
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }

    private var foregroundColor: Color {
        if prominent { return .white }
        if destructive && isHovered && isEnabled { return .red }
        return .primary
    }

    private var standardFill: Color {
        if destructive && isHovered && isEnabled {
            return Color.red.opacity(0.14)
        }
        return (isHovered && isEnabled) ? DesignTokens.controlHoverFill : DesignTokens.controlFill
    }

    private var borderColor: Color {
        if prominent {
            return Color.white.opacity(0.28)
        }
        if destructive && isHovered && isEnabled {
            return Color.red.opacity(0.32)
        }
        return (isHovered && isEnabled) ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder
    }
}

extension ButtonStyle where Self == SoftSurfaceButtonStyle {
    static var softSurface: SoftSurfaceButtonStyle { SoftSurfaceButtonStyle() }
    static func softSurface(
        prominent: Bool = false,
        tint: Color = .accentColor,
        size: SoftButtonSize = .small,
        fullWidth: Bool = false,
        destructive: Bool = false,
        allowsMultiline: Bool = false
    ) -> SoftSurfaceButtonStyle {
        SoftSurfaceButtonStyle(
            prominent: prominent,
            tint: tint,
            size: size,
            fullWidth: fullWidth,
            destructive: destructive,
            allowsMultiline: allowsMultiline
        )
    }
}

// MARK: - Icon Circle Button Style

struct IconCircleButtonStyle: ButtonStyle {
    var size: CGFloat = 22
    var destructive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        IconCircleButtonWrapper(
            isPressed: configuration.isPressed,
            size: size,
            destructive: destructive
        ) {
            configuration.label
        }
    }
}

private struct IconCircleButtonWrapper<Content: View>: View {
    let isPressed: Bool
    let size: CGFloat
    let destructive: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .foregroundStyle(foregroundColor)
            .frame(width: size, height: size)
            .background(fillColor, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(
                        isHovered && isEnabled
                            ? (destructive ? Color.red.opacity(0.32) : DesignTokens.cardHoverBorder)
                            : DesignTokens.cardBorder.opacity(0.7),
                        lineWidth: 0.75
                    )
            )
            .scaleEffect(isPressed && !reduceMotion ? 0.93 : 1.0)
            .opacity(isEnabled ? 1.0 : 0.45)
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isPressed)
            .animation(reduceMotion ? nil : DesignTokens.quickSpring, value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }

    private var foregroundColor: Color {
        guard isHovered && isEnabled else { return .secondary }
        return destructive ? .red : .primary
    }

    private var fillColor: Color {
        if destructive && isHovered && isEnabled {
            return Color.red.opacity(0.16)
        }
        return (isHovered && isEnabled) ? DesignTokens.controlHoverFill : DesignTokens.controlFill.opacity(0.75)
    }
}

extension ButtonStyle where Self == IconCircleButtonStyle {
    static var iconCircle: IconCircleButtonStyle { IconCircleButtonStyle() }
    static func iconCircle(size: CGFloat = 22, destructive: Bool = false) -> IconCircleButtonStyle {
        IconCircleButtonStyle(size: size, destructive: destructive)
    }
}

// MARK: - Matched Tab Bar

struct MatchedTabItem: Identifiable {
    let tag: Int
    let title: String
    let icon: String

    var id: Int { tag }
}

struct MatchedTabBar: View {
    let items: [MatchedTabItem]
    @Binding var selection: Int
    var stacked: Bool = false
    @Namespace private var tabNamespace
    @State private var hoveredTag: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(items) { item in
                let isSelected = selection == item.tag
                let isHovered = hoveredTag == item.tag
                Button {
                    if reduceMotion {
                        selection = item.tag
                    } else {
                        withAnimation(DesignTokens.quickSpring) {
                            selection = item.tag
                        }
                    }
                } label: {
                    Group {
                        if stacked {
                            VStack(spacing: 3) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                Text(item.title)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.8)
                                    .frame(minHeight: 28, alignment: .center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                Text(item.title)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                    }
                    .foregroundStyle(isSelected ? Color.primary : (isHovered ? Color.primary.opacity(0.85) : Color.secondary))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(NSColor.controlBackgroundColor).opacity(0.85))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(DesignTokens.cardElevatedFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(DesignTokens.panelTopBorder.opacity(0.55), lineWidth: 0.75)
                                )
                                .shadow(color: Color.black.opacity(0.14), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "activeTab", in: tabNamespace)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(DesignTokens.controlFill.opacity(0.6))
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onHover { hovering in
                    if reduceMotion {
                        hoveredTag = hovering ? item.tag : (hoveredTag == item.tag ? nil : hoveredTag)
                    } else {
                        withAnimation(DesignTokens.quickSpring) {
                            hoveredTag = hovering ? item.tag : (hoveredTag == item.tag ? nil : hoveredTag)
                        }
                    }
                }
            }
        }
        .padding(3)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }
}

// MARK: - Live Pulse Dot

struct LivePulseDot: View {
    var size: CGFloat = 7
    var color: Color = DesignTokens.emerald
    var isActive: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                Circle()
                    .fill(color.opacity(0.45))
                    .frame(width: size, height: size)
                    .scaleEffect(pulsing ? 2.1 : 1.0)
                    .opacity(pulsing ? 0.0 : 0.65)
                    .animation(
                        .easeOut(duration: 1.8).repeatForever(autoreverses: false),
                        value: pulsing
                    )
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
                .shadow(color: color.opacity(0.4), radius: 3)
        }
        .frame(width: size * 2, height: size * 2)
        .onAppear {
            if isActive && !reduceMotion {
                pulsing = true
            }
        }
        .onChange(of: isActive) { active in
            pulsing = active && !reduceMotion
        }
    }
}

// MARK: - Checkerboard Background

struct CheckerboardBackground: View {
    var tileSize: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let cols = Int(ceil(size.width / tileSize))
            let rows = Int(ceil(size.height / tileSize))
            let lightTile = Color.primary.opacity(0.04)
            let darkTile = Color.primary.opacity(0.085)

            for row in 0..<rows {
                for col in 0..<cols {
                    let isEven = (row + col).isMultiple(of: 2)
                    let rect = CGRect(
                        x: CGFloat(col) * tileSize,
                        y: CGFloat(row) * tileSize,
                        width: tileSize,
                        height: tileSize
                    )
                    context.fill(Path(rect), with: .color(isEven ? lightTile : darkTile))
                }
            }
        }
    }
}

// MARK: - Interactive Row / Card Hover Style

struct InteractiveCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 8
    var isSelected: Bool = false
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(isHovered ? 0.16 : 0.12)
                            : (isHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill)
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color.accentColor.opacity(isHovered ? 0.55 : 0.4)
                            : (isHovered ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder),
                        lineWidth: 1
                    )
            }
            .onHover { hovering in
                withAnimation(DesignTokens.quickSpring) {
                    isHovered = hovering
                }
            }
    }
}

extension View {
    func interactiveCard(cornerRadius: CGFloat = 8, isSelected: Bool = false) -> some View {
        modifier(InteractiveCardModifier(cornerRadius: cornerRadius, isSelected: isSelected))
    }
}

// MARK: - Glassmorphic & Floating Surface Styles

struct FloatingSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 16
    var accentColor: Color = .accentColor
    var isHighlighted: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(DesignTokens.floatingTintFill)
                    if isHighlighted {
                        shape.fill(
                            RadialGradient(
                                colors: [accentColor.opacity(0.20), accentColor.opacity(0.04)],
                                center: .center,
                                startRadius: 12,
                                endRadius: 210
                            )
                        )
                    }
                }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                isHighlighted ? accentColor : DesignTokens.panelTopBorder,
                                isHighlighted ? accentColor.opacity(0.55) : DesignTokens.panelBottomBorder
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isHighlighted ? 1.5 : 1.0
                    )
            }
            .overlay {
                shape
                    .stroke(DesignTokens.floatingOuterStroke, lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.26), radius: 14, y: 6)
            .shadow(color: Color.black.opacity(0.12), radius: 3, y: 1)
    }
}

struct GlassPanelModifier: ViewModifier {
    var cornerRadius: CGFloat = 14
    var isProminent: Bool = false

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.regularMaterial)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(DesignTokens.floatingTintFill)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                DesignTokens.panelTopBorder.opacity(isProminent ? 1.0 : 0.85),
                                DesignTokens.panelBottomBorder
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            }
    }
}

extension View {
    func floatingSurface(
        cornerRadius: CGFloat = 16,
        accentColor: Color = .accentColor,
        isHighlighted: Bool = false
    ) -> some View {
        modifier(FloatingSurfaceModifier(
            cornerRadius: cornerRadius,
            accentColor: accentColor,
            isHighlighted: isHighlighted
        ))
    }

    func glassPanel(cornerRadius: CGFloat = 14, isProminent: Bool = false) -> some View {
        modifier(GlassPanelModifier(cornerRadius: cornerRadius, isProminent: isProminent))
    }
}

// MARK: - App Brand Icon

struct AppBrandIcon: View {
    var size: CGFloat = 28
    var cornerRadius: CGFloat? = nil

    private var squircleRadius: CGFloat {
        cornerRadius ?? (size * 0.224)
    }

    private var iconImage: NSImage? {
        if let img = NSImage(named: "AppLogo") { return img }
        if let img = NSImage(named: "AppIcon") { return img }
        if let bundleURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: bundleURL) {
            return img
        }
        return NSApp.applicationIconImage
    }

    var body: some View {
        ZStack {
            if let image = iconImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: squircleRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: squircleRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.35),
                                        Color.white.opacity(0.08)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: Color.black.opacity(0.2), radius: 2, y: 1)
            } else {
                RoundedRectangle(cornerRadius: squircleRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color(red: 0.08, green: 0.40, blue: 0.90)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)
                    .overlay(
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: size * 0.48, weight: .bold))
                            .foregroundStyle(.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: squircleRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.3), lineWidth: 0.75)
                    )
                    .shadow(color: Color.accentColor.opacity(0.35), radius: 3, y: 1)
            }
        }
    }
}

// MARK: - Micro Status Badges

struct StatusBadge: View {
    let title: String
    var systemImage: String? = nil
    var color: Color = .accentColor
    var isSubtle: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .foregroundStyle(color)
        .background(color.opacity(isSubtle ? 0.10 : 0.18), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(color.opacity(isSubtle ? 0.20 : 0.35), lineWidth: 0.75)
        )
    }
}

// MARK: - Clean Metric Card

struct MetricCounterCard: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var icon: String? = nil
    var tintColor: Color = .primary
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(DesignTokens.smoothSpring, value: value)
                .foregroundStyle(tintColor)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isHovered ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder,
                    lineWidth: 0.75
                )
        )
        .onHover { hovering in
            withAnimation(DesignTokens.quickSpring) {
                isHovered = hovering
            }
        }
    }
}


// MARK: - Wrapping Layout

/// Lays out children left-to-right and wraps overflowing items onto new rows.
/// Used for action rows whose localized button titles vary widely in width.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat? = nil
    var alignment: HorizontalAlignment = .leading

    private var verticalSpacing: CGFloat { rowSpacing ?? spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrangeRows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(CGFloat.zero) { $0 + $1.height } + verticalSpacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width.map { min($0, maxWidth) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrangeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x: CGFloat
            switch alignment {
            case .center: x = bounds.midX - row.width / 2
            case .trailing: x = bounds.maxX - row.width
            default: x = bounds.minX
            }
            for item in row.items {
                let size = subviews[item.index].sizeThatFits(.unspecified)
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrangeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let proposedWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && proposedWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((index, size))
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}
