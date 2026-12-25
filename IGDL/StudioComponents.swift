import SwiftUI

/// A distinctive studio canvas: deep ink, soft red light, fine grid lines
/// and a restrained acid accent. The decoration never intercepts taps.
struct StudioBackdrop: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.bg
                RadialGradient(
                    colors: [Theme.red.opacity(0.20), .clear],
                    center: .topTrailing,
                    startRadius: 8,
                    endRadius: max(geometry.size.width, geometry.size.height) * 0.78
                )
                Circle()
                    .stroke(Theme.acid.opacity(0.075), lineWidth: 1)
                    .frame(width: 320, height: 320)
                    .offset(x: geometry.size.width * 0.43, y: -geometry.size.height * 0.27)
                Circle()
                    .stroke(Theme.red.opacity(0.10), lineWidth: 1)
                    .frame(width: 470, height: 470)
                    .offset(x: geometry.size.width * 0.40, y: -geometry.size.height * 0.22)
                Path { path in
                    let step: CGFloat = 34
                    stride(from: 0, through: geometry.size.width, by: step).forEach { x in
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                    }
                    stride(from: 0, through: geometry.size.height, by: step).forEach { y in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }
                }
                .stroke(Theme.text.opacity(0.025), lineWidth: 0.5)
            }
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct StudioMark: View {
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 7 : 10) {
            ZStack {
                RoundedRectangle(cornerRadius: compact ? 10 : 13, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Theme.red, Theme.redDark],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "waveform.path")
                    .font(.system(size: compact ? 15 : 19, weight: .black))
                    .foregroundColor(.white)
            }
            .frame(width: compact ? 34 : 42, height: compact ? 34 : 42)
            VStack(alignment: .leading, spacing: 1) {
                Text("IGDL")
                    .font(.system(size: compact ? 15 : 17, weight: .black, design: .rounded))
                    .tracking(1.2)
                    .foregroundColor(Theme.text)
                if !compact {
                    Text("MEDIA STUDIO")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .tracking(2.0)
                        .foregroundColor(Theme.sub)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("IGDL Media Studio")
    }
}

struct StudioEyebrow: View {
    var text: String
    var color: Color = Theme.acid

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text.uppercased())
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(1.8)
                .foregroundColor(color)
        }
        .accessibilityLabel(text)
    }
}

struct StudioPanel<Content: View>: View {
    var padding: CGFloat = 16
    var radius: CGFloat = 22
    @ViewBuilder var content: Content

    init(padding: CGFloat = 16, radius: CGFloat = 22,
         @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.radius = radius
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Theme.surface.opacity(0.68)))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Theme.text.opacity(0.09), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.16), radius: 22, y: 10)
            }
    }
}

struct StudioPill: View {
    var title: String
    var symbol: String? = nil
    var tint: Color = Theme.acid

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            }
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(0.11), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.opacity(0.2), lineWidth: 0.7))
    }
}

struct StudioActionButton: View {
    var title: String
    var symbol: String = "arrow.down.to.line"
    var busy: Bool = false
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if busy {
                    ProgressView().tint(.black).frame(width: 19, height: 19)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .black))
                }
                Text(title.uppercased())
                    .font(.system(size: 13, weight: .black, design: .rounded))
                    .tracking(1.1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .black))
                    .opacity(0.65)
            }
            .foregroundColor(.black)
            .padding(.horizontal, 17)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(
                LinearGradient(colors: [Theme.acid, Color(red: 0.66, green: 0.94, blue: 0.30)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8))
            .shadow(color: Theme.acid.opacity(enabled && !busy ? 0.18 : 0),
                    radius: 16, y: 6)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled || busy)
        .opacity(enabled && !busy ? 1 : 0.54)
    }
}

struct StudioMetric: View {
    var value: String
    var label: String
    var symbol: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Theme.acid)
                .frame(width: 30, height: 30)
                .background(Theme.acid.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.system(size: 15, weight: .black, design: .rounded))
                    .foregroundColor(Theme.text)
                Text(label.uppercased())
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .tracking(1.0)
                    .foregroundColor(Theme.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
