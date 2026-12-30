import SwiftUI
import PocketCore

/// Global streaming, input, keyboard, clipboard, and power settings.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Display & Streaming") {
                    Picker("Default Color Depth", selection: $settings.colorQuality) {
                        ForEach(ColorQuality.allCases) { q in
                            Text(q.rawValue).tag(q)
                        }
                    }
                    Picker("Maximum Frame Rate", selection: $settings.maxFPS) {
                        Text("15 FPS (Battery saver)").tag(15)
                        Text("30 FPS (Balanced)").tag(30)
                        Text("60 FPS (Smooth)").tag(60)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Metal Render Scale")
                            Spacer()
                            Text("\(Int(settings.renderScale * 100))%").foregroundColor(.secondary)
                        }
                        Slider(value: $settings.renderScale, in: 0.5...1.0, step: 0.1)
                    }
                    Toggle("Bilinear Smooth Scaling", isOn: $settings.smoothScaling)
                    Toggle("Use ZRLE Compression (zlib)", isOn: $settings.useZRLE)
                }

                Section("Touch & Pointer") {
                    Picker("Touch Mode", selection: $settings.pointerMode) {
                        ForEach(PointerMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Trackpad Pointer Speed")
                            Spacer()
                            Text(String(format: "%.1f×", settings.cursorSpeed)).foregroundColor(.secondary)
                        }
                        Slider(value: $settings.cursorSpeed, in: 0.4...2.5, step: 0.1)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Scroll Speed")
                            Spacer()
                            Text(String(format: "%.1f×", settings.scrollSpeed)).foregroundColor(.secondary)
                        }
                        Slider(value: $settings.scrollSpeed, in: 0.4...2.5, step: 0.1)
                    }
                    Toggle("Natural Scroll Direction", isOn: $settings.invertScroll)
                }

                Section("Keyboard & Clipboard") {
                    Picker("Command (⌘) Keysym", selection: $settings.commandKey) {
                        ForEach(CommandKeyMapping.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    Toggle("Sync Mac Clipboard to iPhone", isOn: $settings.syncClipboardFromMac)
                }

                Section("Power & Diagnostics") {
                    Toggle("Adaptive Thermal / Low Power Pacing", isOn: $settings.adaptiveQuality)
                    Toggle("Keep Screen Awake While Connected", isOn: $settings.keepAwake)
                    Toggle("Show Performance HUD by Default", isOn: $settings.showPerformanceHUD)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
