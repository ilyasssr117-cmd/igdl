import SwiftUI

enum IgdlTab: Int, CaseIterable {
    case download, profile, library, settings

    var label: String {
        switch self {
        case .download: return "Studio"
        case .profile: return "Creator"
        case .library: return "Library"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .download: return "waveform.path"
        case .profile: return "person.crop.square"
        case .library: return "square.stack.3d.up.fill"
        case .settings: return "slider.horizontal.3"
        }
    }
}

/// Floating studio dock. Each destination is a real Button (VoiceOver,
/// Switch Control and keyboard activation work without the old drag-only
/// gesture). The moving capsule keeps the playful, custom visual identity.
struct Dock: View {
    @Binding var tab: IgdlTab
    var libraryBadge: Int = 0

    private static let inactive = Color(red: 0x8E / 255, green: 0x8E / 255,
                                        blue: 0x93 / 255)

    var body: some View {
        GeometryReader { geo in
            let count = CGFloat(IgdlTab.allCases.count)
            let slot = (geo.size.width - 10) / count
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .fill(Theme.acid.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .strokeBorder(Theme.acid.opacity(0.24), lineWidth: 0.7))
                    .frame(width: slot - 4, height: Theme.dockHeight - 10)
                    .offset(x: CGFloat(tab.rawValue) * slot + 2)
                    .animation(.spring(response: 0.34, dampingFraction: 0.78), value: tab)

                HStack(spacing: 0) {
                    ForEach(IgdlTab.allCases, id: \.rawValue) { item in
                        let active = tab == item
                        Button {
                            guard tab != item else { return }
                            hapticSelection()
                            // No withAnimation: it crossfaded all four
                            // live pages (glass blur included) and taps
                            // felt delayed. The capsule animates itself
                            // via .animation(value: tab) above.
                            tab = item
                        } label: {
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 20, weight: .semibold))
                                        .foregroundColor(active ? Theme.acid : Self.inactive)
                                        .scaleEffect(active ? 1.08 : 1)
                                    if item == .library && libraryBadge > 0 {
                                        Text("\(libraryBadge)")
                                            .font(.system(size: 9, weight: .black, design: .rounded))
                                            .foregroundColor(.black)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Theme.acid, in: Capsule())
                                            .offset(x: 10, y: -6)
                                    }
                                }
                                Text(item.label)
                                    .font(.system(size: 10, weight: active ? .black : .medium,
                                                  design: .rounded))
                                    .tracking(0.2)
                                    .foregroundColor(active ? Theme.acid : Self.inactive)
                            }
                            .frame(width: slot, height: Theme.dockHeight - 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(item.label)
                        .accessibilityValue(active ? "Selected" : "")
                    }
                }
            }
            .padding(5)
        }
        .frame(height: Theme.dockHeight)
        .background { GlassBackground(radius: Theme.radiusDock) }
        .accessibilityElement(children: .contain)
    }
}
