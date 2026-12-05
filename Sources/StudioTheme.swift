import SwiftUI
import UIKit

enum StudioTheme {
    // A restrained coral accent; native semantic surfaces keep light/dark contrast.
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.68, blue: 0.60, alpha: 1)
            : UIColor(red: 0.66, green: 0.23, blue: 0.20, alpha: 1)
    })
    static let primaryButton = Color(red: 0.66, green: 0.23, blue: 0.20)
    static func time(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return String(format:"%d:%02d", value/60, value%60)
    }
}

extension View {
    func studioCard() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct StudioActionRow: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                .foregroundStyle(StudioTheme.accent).frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }.studioCard().contentShape(Rectangle()).accessibilityElement(children: .ignore)
            .accessibilityLabel(title).accessibilityHint(detail)
    }
}

struct StudioMixer: View {
    @ObservedObject var player: Player
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(player.voices.enumerated()), id: \.offset) { index, name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button("Mute") { player.mute(index) }
                                .tint(player.muted.contains(index) ? StudioTheme.accent : .secondary)
                                .accessibilityLabel("Mute " + name)
                                .accessibilityValue(player.muted.contains(index) ? "On" : "Off")
                            Button("Solo") { player.solo(index) }
                                .tint(player.soloed.contains(index) ? StudioTheme.accent : .secondary)
                                .accessibilityLabel("Solo " + name)
                                .accessibilityValue(player.soloed.contains(index) ? "On" : "Off")
                        }.buttonStyle(.bordered).disabled(!player.hasLive)
                    }
                } footer: {
                    Text("Mute and solo apply to live playback and your next edited export.")
                }
                if !player.muted.isEmpty || !player.soloed.isEmpty {
                    Button("Reset mix") { player.clearMix() }
                }
            }.navigationTitle("Mixer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
