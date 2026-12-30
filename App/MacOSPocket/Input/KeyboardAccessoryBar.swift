import UIKit
import SwiftUI
import PocketCore

/// SwiftUI toolbar hosted inside a UIHostingController as the software keyboard's `inputAccessoryView`.
/// Gives one-tap access to real macOS keys absent from the iOS software keyboard:
/// Esc, Tab, ⌃, ⌥, ⌘, ⇧ (single tap = latch, double tap = lock), arrow keys, forward delete, F1–F12.
struct KeyboardAccessoryContent: View {
    @ObservedObject var input: InputManager
    let onDismissKeyboard: () -> Void
    @State private var showFunctionKeys = false

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    keyButton("esc") { input.sendKey(KeySym.escape) }
                    keyButton("tab") { input.sendKey(KeySym.tab) }

                    Divider().frame(height: 22)

                    ForEach(InputManager.Modifier.allCases) { mod in
                        modifierButton(mod)
                    }

                    Divider().frame(height: 22)

                    if showFunctionKeys {
                        ForEach(1...12, id: \.self) { n in
                            keyButton("F\(n)") { input.sendKey(KeySym.function(n)) }
                        }
                    } else {
                        keyButton("←") { input.sendKey(KeySym.left) }
                        keyButton("↓") { input.sendKey(KeySym.down) }
                        keyButton("↑") { input.sendKey(KeySym.up) }
                        keyButton("→") { input.sendKey(KeySym.right) }
                        keyButton("del") { input.sendKey(KeySym.delete) }
                        keyButton("home") { input.sendKey(KeySym.home) }
                        keyButton("end") { input.sendKey(KeySym.end) }
                        keyButton("pg↑") { input.sendKey(KeySym.pageUp) }
                        keyButton("pg↓") { input.sendKey(KeySym.pageDown) }
                    }

                    keyButton(showFunctionKeys ? "nav" : "fn", active: showFunctionKeys) {
                        showFunctionKeys.toggle()
                    }
                }
                .padding(.horizontal, 6)
            }

            Button(action: onDismissKeyboard) {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 38, height: 32)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.trailing, 6)
        }
        .frame(height: 44)
        .background(.ultraThinMaterial)
    }

    private func modifierButton(_ mod: InputManager.Modifier) -> some View {
        let isLocked = input.locked.contains(mod)
        let isLatched = input.latched.contains(mod)
        return Button {
            input.toggle(mod)
        } label: {
            Text(mod.rawValue)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(isLocked || isLatched ? .white : .primary)
                .frame(minWidth: 34, minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isLocked ? Color.accentColor : (isLatched ? Color.accentColor.opacity(0.65) : Color(.tertiarySystemFill)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isLocked ? Color.white.opacity(0.6) : .clear, lineWidth: 1)
                )
        }
        .accessibilityLabel(mod.name)
    }

    private func keyButton(_ title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(active ? .white : .primary)
                .padding(.horizontal, 8)
                .frame(minWidth: 32, minHeight: 32)
                .background(active ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Hosts `KeyboardAccessoryContent` in a UIKit `UIInputView` so it attaches cleanly to `RemoteDisplayView`.
@MainActor
final class KeyboardAccessoryHost {
    let view: UIInputView
    private let hostingController: UIHostingController<KeyboardAccessoryContent>

    init(input: InputManager, onDismiss: @escaping () -> Void) {
        let content = KeyboardAccessoryContent(input: input, onDismissKeyboard: onDismiss)
        let hc = UIHostingController(rootView: content)
        hc.view.backgroundColor = .clear
        let iv = UIInputView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 44), inputViewStyle: .keyboard)
        iv.allowsSelfSizing = true
        hc.view.translatesAutoresizingMaskIntoConstraints = false
        iv.addSubview(hc.view)
        NSLayoutConstraint.activate([
            hc.view.leadingAnchor.constraint(equalTo: iv.leadingAnchor),
            hc.view.trailingAnchor.constraint(equalTo: iv.trailingAnchor),
            hc.view.topAnchor.constraint(equalTo: iv.topAnchor),
            hc.view.bottomAnchor.constraint(equalTo: iv.bottomAnchor),
            hc.view.heightAnchor.constraint(equalToConstant: 44),
        ])
        self.hostingController = hc
        self.view = iv
    }
}
