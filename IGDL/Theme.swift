import SwiftUI
import UIKit

/// IGDL Media Studio design tokens: ink surfaces, signal-red
/// brand identity and an electric-lime action accent. Dynamic
/// colors preserve contrast in both system appearances.
/// Light values are Dart's too; the Dark toggle drives the
/// trait collection, so dynamic colors follow it.
enum Theme {
    static let red = Color(red: 1.0, green: 0x2F / 255, blue: 0x55 / 255)
    static let redDark = Color(red: 0xD9 / 255, green: 0x04 / 255, blue: 0x35 / 255)
    /// Signature studio accent: electric lime against the ink canvas.
    static let acid = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.78, green: 1.0, blue: 0.34, alpha: 1)
            : UIColor(red: 0.25, green: 0.49, blue: 0.02, alpha: 1)
    })
    static let electricBlue = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.34, green: 0.76, blue: 1.0, alpha: 1)
            : UIColor(red: 0.05, green: 0.35, blue: 0.68, alpha: 1)
    })

    private static func dyn(_ dark: (Int, Int, Int),
                            _ light: (Int, Int, Int)) -> Color {
        Color(UIColor { trait in
            let c = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255,
                           blue: CGFloat(c.2) / 255, alpha: 1)
        })
    }

    static let bg = dyn((0x0B, 0x0B, 0x0D), (0xFF, 0xFF, 0xFF))
    static let groupBg = dyn((0x0B, 0x0B, 0x0D), (0xF2, 0xF2, 0xF7))
    static let surface = dyn((0x1A, 0x1A, 0x1E), (0xFF, 0xFF, 0xFF))
    static let surface2 = dyn((0x2C, 0x2C, 0x2E), (0xE5, 0xE5, 0xEA))
    static let fill = dyn((0x1D, 0x1D, 0x1F), (0xEE, 0xEE, 0xF0))
    static let line = dyn((0x2E, 0x2E, 0x33), (0xD8, 0xD8, 0xDE))
    static let text = dyn((0xFF, 0xFF, 0xFF), (0x00, 0x00, 0x00))
    static let sub = dyn((0x98, 0x98, 0x9F), (0x6C, 0x6C, 0x70))
    /// Glass tint: #141418 at 0x59 alpha dark, #F7F7F9 at 0x99 light.
    static let glassTint = Color(UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0x14 / 255, green: 0x14 / 255, blue: 0x18 / 255,
                      alpha: 0x59 / 255)
            : UIColor(red: 0xF7 / 255, green: 0xF7 / 255, blue: 0xF9 / 255,
                      alpha: 0x99 / 255)
    })

    // Radii (Dart Radii)
    static let radiusPill: CGFloat = 999
    static let radiusDock: CGFloat = 28
    static let radiusButton: CGFloat = 16
    static let radiusCard: CGFloat = 18

    static let dockHeight: CGFloat = 58
    /// Dart margin: 16 phone, 24 when shortest side >= 600.
    static var margin: CGFloat {
        min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) < 600
            ? 16 : 24
    }
    /// Content bottom padding inside the safe area. Dart pads
    /// dockBar+40 (98) / dockInset (58+gap+24) from the screen
    /// edge; SwiftUI content already sits above the safe area,
    /// so these are the same visual gaps on a Face ID phone.
    static let pageBottom: CGFloat = 64
    static let dockInset: CGFloat = 78

    // Motion (Dart Motion): quick 120ms, normal 220ms, easeOutCubic.
    static let quick = Animation.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.12)
    static let normal = Animation.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.22)
}

// MARK: - Text styles (Dart N.*)

extension View {
    /// 32 / w700 / -0.6
    func largeTitleStyle() -> some View {
        font(.system(size: 32, weight: .bold)).tracking(-0.6)
            .foregroundColor(Theme.text)
    }
    /// 22 / w700 / -0.4
    func titleStyle() -> some View {
        font(.system(size: 22, weight: .bold)).tracking(-0.4)
            .foregroundColor(Theme.text)
    }
    /// 19 / w700 / -0.3
    func headStyle() -> some View {
        font(.system(size: 19, weight: .bold)).tracking(-0.3)
            .foregroundColor(Theme.text)
    }
    /// 15 / sub
    func bodyStyle() -> some View {
        font(.system(size: 15)).foregroundColor(Theme.sub)
    }
    /// 15 / text
    func labelStyle() -> some View {
        font(.system(size: 15)).foregroundColor(Theme.text)
    }
    /// 12 / sub
    func captionStyle() -> some View {
        font(.system(size: 12)).foregroundColor(Theme.sub)
    }
    /// 11 / w600 / +1.2 / red, uppercased by caller
    func overlineStyle() -> some View {
        font(.system(size: 11, weight: .semibold)).tracking(1.2)
            .foregroundColor(Theme.red)
    }
}

// MARK: - Glass (Dart GlassSurface)

/// Blur material + tint + diagonal light gradient + 0.7 rim,
/// shadow black 0.45 / blur 24 / y 8. Glass toggle off (or
/// Reduce Transparency) falls back to the solid surface fill
/// with a white 0.08 rim, like Dart's opaque path.
struct GlassBackground: View {
    var radius: CGFloat = Theme.radiusDock
    var shadow: Bool = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Read, not observed: this view sits in grid cells and
        // must not re-render on every downloads signal. The
        // toggle re-renders via Settings/tab switch.
        let opaque = !Store.shared.glass || reduceTransparency
        ZStack {
            if opaque {
                shape.fill(Theme.surface)
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Theme.glassTint)
                shape.fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(scheme == .dark ? 0.18 : 0.5),
                              location: 0),
                        .init(color: .white.opacity(0), location: 0.7),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .overlay(shape.strokeBorder(
            scheme == .dark
                ? Color.white.opacity(opaque ? 0.08 : 0.16)
                : Color.black.opacity(0.08),
            lineWidth: 0.7))
        .shadow(color: shadow && !opaque
                ? .black.opacity(scheme == .dark ? 0.45 : 0.14) : .clear,
                radius: 24, y: 8)
    }
}

// MARK: - Buttons (Dart Pressable / RedButton / SoftButton)

/// Pressable: scale 0.97, 120ms easeOutCubic, NO opacity change.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
    }
}

/// Primary red button: height 52, radius 16, icon 19, label
/// 16 w600, busy spinner 18. Disabled = surface2.
struct RedButton: View {
    var label: String
    var icon: String? = nil
    var busy: Bool = false
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView().tint(.white)
                        .frame(width: 18, height: 18)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 19))
                }
                Text(label)
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(enabled && !busy ? Theme.redDark : Theme.surface2)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusButton,
                                        style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusButton,
                                           style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled || busy)
    }
}

/// Secondary grouped-surface button: height 48, horizontal
/// padding 16, radius 16, fill, icon 18, spacing 7, label
/// 15 w600 one line. `expand` fills the row (Dart parents wrap
/// it in Expanded); Paste/Open shrink-wrap like Dart.
struct SoftButton: View {
    var label: String
    var icon: String? = nil
    var danger: Bool = false
    var enabled: Bool = true
    var expand: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18))
                }
                Text(label)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(danger ? Theme.red : Theme.text)
            .padding(.horizontal, 16)
            .frame(maxWidth: expand ? .infinity : nil)
            .frame(height: 48)
            .background(Theme.fill)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusButton,
                                        style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.radiusButton,
                                           style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - Segments / headers / rows (Dart widgets.dart)

/// Segmented control: container padding 3, fill, radius 13;
/// segment height 34, selected radius 10 redDark, label
/// 14 w600, 220ms easeOutCubic, selection haptic.
struct Segments<T: Hashable>: View {
    var values: [T]
    @Binding var selected: T
    var labelOf: (T) -> String
    var onSelect: ((T) -> Void)? = nil

    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let active = value == selected
                Button {
                    hapticSelection()
                    withAnimation(Theme.normal) { selected = value }
                    onSelect?(value)
                } label: {
                    Text(labelOf(value))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(active ? .white : Theme.sub)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 10,
                                                 style: .continuous)
                                    .fill(Theme.redDark)
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(3)
        .background(Theme.fill)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

/// Section header: red overline, spacing 3, title 22 w700.
struct SectionHead: View {
    var overline: String
    var title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(overline.uppercased()).overlineStyle()
            Text(title).titleStyle()
        }
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View { Text(text).titleStyle() }
}

/// Grouped card: surface, radius 18, clipped.
struct GroupCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard,
                                        style: .continuous))
    }
}

/// Grouped row: padding 14/12, icon box 30 radius 8 surface2
/// (red 0.14 when danger), icon 16, spacing 12, label 15,
/// detail caption 12 under the label, chevron 15 sub,
/// divider inset 56, 0.5 line.
struct GroupRow<Trailing: View>: View {
    var icon: String
    var label: String
    var detail: String? = nil
    var danger: Bool = false
    var divider: Bool = true
    var action: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let row = VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundColor(danger ? Theme.red : Theme.text)
                    .frame(width: 30, height: 30)
                    .background(danger ? Theme.red.opacity(0.14)
                                : Theme.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 8,
                                                style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text(label)
                        .font(.system(size: 15))
                        .foregroundColor(danger ? Theme.red : Theme.text)
                    if let detail {
                        Text(detail).captionStyle()
                    }
                }
                Spacer()
                trailing()
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.sub)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            if divider {
                Rectangle().fill(Theme.line)
                    .frame(height: 0.5)
                    .padding(.leading, 56)
            }
        }
        if let action {
            Button(action: action) { row }.buttonStyle(PressStyle())
        } else {
            row
        }
    }
}

extension GroupRow where Trailing == EmptyView {
    init(icon: String, label: String, detail: String? = nil,
         danger: Bool = false, divider: Bool = true,
         action: (() -> Void)? = nil) {
        self.init(icon: icon, label: label, detail: detail, danger: danger,
                  divider: divider, action: action) { EmptyView() }
    }
}

/// Chip: padding 8/3, pill, redDark or surface2, 11 w600.
struct Tag: View {
    var label: String
    var red: Bool = false
    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(red ? .white : Theme.sub)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(red ? Theme.redDark : Theme.surface2)
            .clipShape(Capsule())
    }
}

/// Empty state: padding 48/32, icon 44 sub, spacing 14,
/// head title centered, spacing 6, body centered.
struct EmptyState: View {
    var icon: String
    var title: String
    var message: String
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundColor(Theme.sub)
            Spacer().frame(height: 14)
            Text(title).headStyle().multilineTextAlignment(.center)
            Spacer().frame(height: 6)
            Text(message).bodyStyle().multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 32)
    }
}

/// Thin red progress: height 5, radius 3, red on surface2.
/// Negative value = indeterminate.
struct ThinProgress: View {
    var value: Double
    var body: some View {
        if value < 0 {
            ProgressView().progressViewStyle(.linear).tint(Theme.red)
                .frame(height: 5)
        } else {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Theme.surface2
                Theme.red.frame(
                    width: geo.size.width * CGFloat(min(max(value, 0), 1)))
            }
        }
        .frame(height: 5)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }
}

// MARK: - Toast (Dart toast)

/// Short human toast. No technical words, ever.
@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()
    @Published var message: String?
    private var task: Task<Void, Never>?

    func show(_ text: String) {
        message = text
        task?.cancel()
        task = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if !Task.isCancelled { message = nil }
        }
    }
}

/// Glass radius 22, padding 18/12, text 15 w500 centered,
/// inset 24 each side, bottom = dock gap + 58 + 14 above the
/// screen edge. Never intercepts touches.
struct ToastView: View {
    @ObservedObject var center = ToastCenter.shared

    var body: some View {
        GeometryReader { geo in
            let safeBottom = geo.safeAreaInsets.bottom
            let dockGap = safeBottom > 14 ? safeBottom - 4 : 10
            VStack {
                Spacer()
                if let message = center.message {
                    Text(message)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(Theme.text)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background { GlassBackground(radius: 22) }
                        .padding(.horizontal, 24)
                        .padding(.bottom, dockGap + Theme.dockHeight + 14
                                 - safeBottom)

                }
            }
            .frame(maxWidth: .infinity)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Haptics (Dart Haptics)

func hapticLight() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
}
func hapticSelection() {
    UISelectionFeedbackGenerator().selectionChanged()
}
func hapticSuccess() {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
}
