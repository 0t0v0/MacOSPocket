import Foundation
import Network

/// Discovers Macs advertising Screen Sharing on the local network (Bonjour `_rfb._tcp`)
/// and monitors the active network path (Wi-Fi vs. cellular) for adaptive quality.
@MainActor
final class NetworkManager: ObservableObject {
    struct DiscoveredMac: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    enum Interface: String { case wifi = "Wi-Fi", cellular = "Cellular", wired = "Ethernet", other = "Other", none = "Offline" }

    @Published private(set) var discovered: [DiscoveredMac] = []
    @Published private(set) var browsing = false
    @Published private(set) var browseError: String?
    @Published private(set) var interface: Interface = .other
    @Published private(set) var isExpensive = false
    @Published private(set) var isConstrained = false

    private var browser: NWBrowser?
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let iface: Interface
            if path.status != .satisfied { iface = .none }
            else if path.usesInterfaceType(.wifi) { iface = .wifi }
            else if path.usesInterfaceType(.cellular) { iface = .cellular }
            else if path.usesInterfaceType(.wiredEthernet) { iface = .wired }
            else { iface = .other }
            Task { @MainActor in
                self?.interface = iface
                self?.isExpensive = path.isExpensive
                self?.isConstrained = path.isConstrained
            }
        }
        monitor.start(queue: DispatchQueue(label: "pocket.pathmonitor"))
    }

    func startBrowsing() {
        guard browser == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_rfb._tcp", domain: nil), using: params)
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready: self?.browsing = true; self?.browseError = nil
                case .failed(let e): self?.browsing = false; self?.browseError = "Discovery failed: \(e). Allow Local Network access in Settings."
                case .waiting(let e): self?.browseError = "Waiting for local network permission (\(e))"
                default: break
                }
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let macs = results.compactMap { r -> DiscoveredMac? in
                if case let .service(name, _, _, _) = r.endpoint {
                    return DiscoveredMac(id: "\(r.endpoint)", name: name, endpoint: r.endpoint)
                }
                return nil
            }.sorted { $0.name < $1.name }
            Task { @MainActor in self?.discovered = macs }
        }
        b.start(queue: .main)
        browser = b
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
        browsing = false
    }

    /// Resolves a Bonjour service to a concrete host/port by briefly opening a TCP connection to it.
    nonisolated func resolve(_ mac: DiscoveredMac) async -> (host: String, port: UInt16)? {
        await withCheckedContinuation { cont in
            let conn = NWConnection(to: mac.endpoint, using: .tcp)
            var finished = false
            let finish: ((String, UInt16)?) -> Void = { value in
                guard !finished else { return }
                finished = true
                conn.cancel()
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = conn.currentPath?.remoteEndpoint {
                        // Keep any "%iface" scope: link-local IPv6 addresses need it and getaddrinfo accepts it.
                        finish(("\(host)", port.rawValue))
                    } else { finish(nil) }
                case .failed, .cancelled: finish(nil)
                default: break
                }
            }
            conn.start(queue: DispatchQueue(label: "pocket.resolve"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { conn.queue?.async { finish(nil) } }
        }
    }
}
