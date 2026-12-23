import SwiftUI

enum IgdlTab: Int, CaseIterable {
    case download, profile, library, settings

    var label: String {
        switch self {
        case .download: return "Download"
        case .profile: return "Profile"
        case .library: return "Library"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .download: return "arrow.down.circle.fill"
        case .profile: return "person.crop.circle.fill"
        case .library: return "rectangle.stack.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

/// Floating Liquid Glass dock. Indicator follows the Flutter
/// original: white 0.14 capsule with a red label.
///
/// One gesture for tap and drag, like Dart's onTapUp/onPan:
/// touch down/up selects on release with no competing tap
/// recognizer to wait for, drag moves the indicator with the
/// finger and selection follows, release selects.
struct Dock: View {
    @Binding var tab: IgdlTab
    var libraryBadge: Int = 0
    @State private var dragX: CGFloat?
    @State private var hoverIndex: Int?

    private static let inactive = Color(red: 0x8E / 255, green: 0x8E / 255,
                                        blue: 0x93 / 255)

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(IgdlTab.allCases.count)
            let slot = (geo.size.width - 10) / count
            let activeIndex = hoverIndex ?? tab.rawValue
            let indicatorX = dragX.map {
                min(max($0 - slot / 2, 0), geo.size.width - 10 - slot)
            } ?? CGFloat(activeIndex) * slot

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 23, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 23, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28),
                                          lineWidth: 0.5))
                    .frame(width: slot - 4, height: Theme.dockHeight - 10)
                    .offset(x: indicatorX + 2)
                    .animation(dragX == nil
                               ? Animation.timingCurve(0.215, 0.61, 0.355, 1,
                                                       duration: 0.23)
                               : nil,
                               value: indicatorX)

                HStack(spacing: 0) {
                    ForEach(IgdlTab.allCases, id: \.rawValue) { item in
                        let active = activeIndex == item.rawValue
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 21, weight: .semibold))
                                    .foregroundColor(active ? Theme.red
                                                     : Self.inactive)
                                    .scaleEffect(active ? 1.08 : 1)
                                    .animation(Theme.quick, value: active)
                                if item == .library && libraryBadge > 0 {
                                    Text("\(libraryBadge)")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Theme.redDark, in: Capsule())
                                        .offset(x: 9, y: -5)
                                }
                            }
                            Text(item.label)
                                .font(.system(size: 10.5,
                                              weight: active ? .bold : .medium))
                                .tracking(0.1)
                                .foregroundColor(active ? Theme.red : Self.inactive)
                        }
                        .frame(width: slot, height: Theme.dockHeight - 10)
                        .contentShape(Rectangle())
                    }
                }
            }
            .padding(5)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x = value.location.x - 5
                        let index = min(max(Int(x / slot), 0),
                                        IgdlTab.allCases.count - 1)
                        if hoverIndex != index {
                            if hoverIndex != nil { hapticSelection() }
                            hoverIndex = index
                        }
                        dragX = x
                    }
                    .onEnded { value in
                        let x = value.location.x - 5
                        let index = min(max(Int(x / slot), 0),
                                        IgdlTab.allCases.count - 1)
                        dragX = nil
                        hoverIndex = nil
                        if let target = IgdlTab(rawValue: index),
                           target != tab {
                            hapticLight()
                            tab = target
                        }
                    })
        }
        .frame(height: Theme.dockHeight)
        .background { GlassBackground(radius: Theme.radiusDock) }
    }
}
