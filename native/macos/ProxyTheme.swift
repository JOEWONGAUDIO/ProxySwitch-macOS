import SwiftUI

enum ProxyTheme {
    static let blue = LinearGradient(colors: [
        Color(red: 40 / 255, green: 122 / 255, blue: 1),
        Color(red: 21 / 255, green: 89 / 255, blue: 243 / 255)
    ], startPoint: .topLeading, endPoint: .bottomTrailing)

    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.50, green: 0.70, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.10, green: 0.38, blue: 0.92, alpha: 1)
    })
}

struct PillButtonStyle: ButtonStyle {
    var primary = false
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let prominent = primary && enabled
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: primary ? .semibold : .regular))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, compact ? 13 : 16)
            .frame(height: compact ? 29 : 34)
            .background {
                if prominent {
                    Capsule().fill(ProxyTheme.blue)
                        .overlay {
                            Capsule().strokeBorder(.linearGradient(colors: [.white.opacity(0.32), .clear],
                                                                  startPoint: .top, endPoint: .center), lineWidth: 1)
                        }
                        .shadow(color: Color.blue.opacity(0.20), radius: 5, y: 3)
                } else {
                    Capsule(style: .circular).fill(.quaternary)
                        .overlay { Capsule(style: .circular).fill(Color(nsColor: .controlBackgroundColor)).padding(1) }
                }
            }
            .overlay { Capsule().fill(.black.opacity(configuration.isPressed ? 0.12 : 0)) }
            .contentShape(Capsule())
            .opacity(enabled ? 1 : 0.44)
    }
}

struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Icon(label: configuration.label, pressed: configuration.isPressed, enabled: enabled)
    }

    private struct Icon: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let enabled: Bool
        @State private var hovering = false

        var body: some View {
            label.frame(width: 29, height: 29)
                .foregroundStyle(enabled && hovering ? ProxyTheme.accent : Color.secondary)
                .background(ProxyTheme.accent.opacity(pressed ? 0.22 : (enabled && hovering ? 0.11 : 0)), in: Circle())
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .opacity(enabled ? 1 : 0.45)
        }
    }
}

struct BlueSwitchStyle: ToggleStyle {
    var showsLabel = true
    var busy = false
    var alignTrailing = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 9) {
                if showsLabel { configuration.label }
                if alignTrailing { Spacer(minLength: 8) }
                ZStack {
                    Capsule().fill(Color.primary.opacity(0.17))
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        if on && enabled { Capsule().fill(ProxyTheme.blue) }
                        Circle().fill(.white).frame(width: 16, height: 16).padding(2.5)
                            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                            .frame(maxWidth: .infinity, alignment: on ? .trailing : .leading)
                    }
                }
                .frame(width: 40, height: 21)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: on)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch).disabled(busy)
        }
    }
}
