import SwiftUI

/// The models to choose from, one below the other. The chosen one opens to show what it still needs:
/// an API key, or a download.
struct ModelPicker: View {
    @Binding var model: TranscriptionModel
    @ObservedObject var installer: HaasModelInstaller
    let hasKey: Bool
    /// Returns whether the key was saved.
    let saveKey: (String) -> Bool
    var deleteKey: (() -> Void)?
    /// Puts the cursor in the key field as soon as it shows.
    var focusesKey = false
    @State private var key = ""
    @State private var keyFailed = false

    var body: some View {
        VStack(spacing: Space.s) {
            ForEach(TranscriptionModel.choices(chosen: model)) { choice in
                let isChosen = choice == model
                VStack(alignment: .leading, spacing: 0) {
                    Button { model = choice } label: { row(choice, isChosen: isChosen) }
                        .buttonStyle(ModelRowStyle())
                        .accessibilityLabel("\(choice.name)、\(choice.provider.title)、\(choice.summary)")
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    if isChosen {
                        VStack(alignment: .leading, spacing: Space.m) {
                            switch choice.need {
                            case .apiKey: keyEntry
                            case .download: HaasModelPanel(installer: installer)
                            }
                            Text(choice.provider.explanation).type(.caption).foregroundStyle(Theme.faintInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, Space.m).padding(.bottom, Space.m)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: Radius.menu, style: .continuous)
                    .strokeBorder(isChosen ? Theme.faintInk : Theme.hairline))
            }
        }
    }

    private func row(_ choice: TranscriptionModel, isChosen: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").type(.icon)
                .foregroundStyle(isChosen ? Theme.ink : Theme.faintInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.name).type(.body, strong: true).foregroundStyle(Theme.ink)
                Text(choice.summary).type(.caption).foregroundStyle(Theme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s)
            Text(choice.provider.title).type(.caption).foregroundStyle(Theme.faintInk)
        }
    }

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            APIKeyField(key: $key, focusesOnAppear: focusesKey, submit: save)
            HStack(spacing: Space.s) {
                Button("保存", action: save)
                    .buttonStyle(SurfaceButtonStyle(kind: .strong, scale: .bar))
                    .disabled(trimmedKey.isEmpty)
                if !hasKey {
                    Link("Groq でキーを作る", destination: URL(string: "https://console.groq.com/keys")!)
                        .buttonStyle(SurfaceButtonStyle(kind: .plain))
                } else if let deleteKey {
                    Button("削除", action: deleteKey)
                        .buttonStyle(SurfaceButtonStyle(kind: .outline, scale: .bar))
                        .accessibilityLabel("Groq の API キーを削除")
                }
                Spacer(minLength: Space.s)
                Label(keyFailed ? "保存できませんでした" : hasKey ? "設定済み" : "未設定",
                      systemImage: keyFailed ? "exclamationmark.triangle.fill" : hasKey ? "checkmark.circle.fill" : "circle")
                    .type(.caption).foregroundStyle(Theme.secondaryInk)
            }
        }
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmedKey.isEmpty else { return }
        keyFailed = !saveKey(trimmedKey)
        if !keyFailed { key = "" }
    }
}

/// A whole row to press, reached with Tab like every other button.
private struct ModelRowStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyboardButton(configuration: configuration, face: Face(), radius: Radius.menu)
    }

    private struct Face: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(Space.m)
                .contentShape(Rectangle())
                .brightness(configuration.isPressed ? -0.05 : 0)
        }
    }
}
