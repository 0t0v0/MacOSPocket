import SwiftUI

@main
struct MacOSPocketApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var vmManager = VirtualMachineManager()
    @StateObject private var network = NetworkManager()

    var body: some Scene {
        WindowGroup {
            Group {
                if let session = vmManager.activeSession {
                    DesktopEnvironment(
                        session: session,
                        settings: settings,
                        onDisconnect: { vmManager.endSession() }
                    )
                } else {
                    HostListView(
                        vmManager: vmManager,
                        network: network,
                        settings: settings
                    )
                }
            }
        }
    }
}
