import SwiftUI

struct OathAmountKeypad: View {
    let format: OathSendAmountFormat
    let amount: String
    let allowsFraction: Bool
    let identifierPrefix: String
    var compact = false
    let onKey: (OathSendKeypadInput.Key) -> Void
    @Environment(\.oathLocalizer) private var strings
    @Environment(\.isEnabled) private var isEnabled

    /// Fixed numeric order in both writing directions, with localized digits
    /// and decimal separator. Native buttons also support VoiceOver activation.
    var body: some View {
        VStack(spacing: compact ? 2 : 4) {
            ForEach(0..<4) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3) { column in
                        keypadButton(key(row: row, column: column))
                    }
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifierPrefix).amount.keypad")
    }

    private func key(row: Int, column: Int) -> OathSendKeypadInput.Key {
        if row < 3 { return .digit(row * 3 + column + 1) }
        return column == 0 ? .decimal : column == 1 ? .digit(0) : .delete
    }

    @ViewBuilder private func keypadButton(_ key: OathSendKeypadInput.Key) -> some View {
        let button = OathButton(feedback: .input) { onKey(key) } label: {
            Group {
                switch key {
                case .digit(let digit): Text(format.digits[digit])
                case .decimal: Text(format.decimalSeparator)
                case .delete, .clear: Image(systemName: "delete.left").font(.system(size: compact ? 22 : 26, weight: .regular))
                }
            }.oathFont(.title2, weight: .medium, size: compact ? 28 : 32)
                .frame(maxWidth: .infinity, minHeight: compact ? 46 : 64)
                .contentShape(Rectangle())
        }.buttonStyle(OathAmountKeyStyle())
            .disabled(key == .delete && amount.isEmpty || key == .decimal && (!allowsFraction || amount.contains(".")))
            .accessibilityLabel(keyLabel(key))
            .accessibilityIdentifier(keyIdentifier(key))
        if key == .delete {
            button
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in clearAmount() })
                .accessibilityAction(named: Text(strings.text(.clear))) { clearAmount() }
        } else {
            button
        }
    }

    private func clearAmount() {
        guard isEnabled, !amount.isEmpty else { return }
        OathHaptics.shared.perform(.input) {
            onKey(.clear)
        }
    }

    private func keyLabel(_ key: OathSendKeypadInput.Key) -> String {
        switch key {
        case .digit(let digit): format.digits[digit]
        case .decimal: strings.text(.sendDecimalSeparator)
        case .delete: strings.text(.deleteDigit)
        case .clear: strings.text(.clear)
        }
    }

    private func keyIdentifier(_ key: OathSendKeypadInput.Key) -> String {
        switch key {
        case .digit(let digit): "\(identifierPrefix).keypad.digit.\(digit)"
        case .decimal: "\(identifierPrefix).keypad.decimal"
        case .delete: "\(identifierPrefix).keypad.delete"
        case .clear: "\(identifierPrefix).keypad.clear"
        }
    }
}

private struct OathAmountKeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
            .background(configuration.isPressed ? Color(uiColor: .tertiarySystemFill) : .clear,
                        in: RoundedRectangle(cornerRadius: 18))
    }
}
