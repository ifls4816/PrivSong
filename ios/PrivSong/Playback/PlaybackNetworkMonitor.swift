import Foundation
import Network
import Observation

/// The Wi-Fi or wired network a path runs over: its interfaces and gateways.
struct NetworkIdentity: Sendable {
    let interfaces: Set<String>
    let gateways: Set<String>

    init(interfaces: Set<String>, gateways: Set<String>) {
        self.interfaces = interfaces
        self.gateways = gateways
    }

    init(path: NWPath) {
        interfaces = Set(
            path.availableInterfaces
                .filter { $0.type == .wifi || $0.type == .wiredEthernet }
                .map(\.name)
        )
        gateways = Set(path.gateways.map { "\($0)" })
    }

    /// Gateways come and go while a network settles (the IPv6 router can show up after IPv4),
    /// so a shared gateway, or one side not knowing its gateways yet, counts as the same network.
    func isSameNetwork(as other: NetworkIdentity) -> Bool {
        interfaces == other.interfaces
            && (gateways.isEmpty || other.gateways.isEmpty || !gateways.isDisjoint(with: other.gateways))
    }

    /// Whether a path update moves to another network rather than settling on the same one: back
    /// online, between cellular and Wi-Fi, or onto another Wi-Fi or wired network. Only those leave
    /// the stream's connection on a network that's gone.
    static func isNetworkChange(
        wasAvailable: Bool,
        wasCellular: Bool,
        isCellular: Bool,
        previous: NetworkIdentity?,
        current: NetworkIdentity
    ) -> Bool {
        // Updates on the same network (addresses and routes settling) change nothing: checking
        // again on each of them made 局域网 and 外网 Wi-Fi flap.
        let changedWiFiNetwork = !isCellular
            && (previous.map { !current.isSameNetwork(as: $0) } ?? true)
        return !wasAvailable || wasCellular != isCellular || changedWiFiNetwork
    }
}

#if os(tvOS)
/// Whether the Apple TV is online, and when it joins another network, which a stream's connection doesn't survive. It
/// stays at home with the server: songs come from the address signed in with, at the 局域网 quality, and nothing looks
/// for another way there.
@MainActor
final class PlaybackNetworkMonitor {
    let kind = PlaybackNetworkKind.localNetwork
    private(set) var isAvailable = true
    private var identity: NetworkIdentity?
    private let pathMonitor = NWPathMonitor()

    /// See the iPhone's, below.
    var onOffline: (() -> Void)?
    var onNetworkChange: ((_ isCellular: Bool) -> Void)?

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isAvailable = path.status == .satisfied
            let identity = NetworkIdentity(path: path)
            Task { @MainActor in self?.handlePathUpdate(isAvailable: isAvailable, identity: identity) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "PrivSong.network-path", qos: .utility))
    }

    private func handlePathUpdate(isAvailable: Bool, identity: NetworkIdentity) {
        let wasAvailable = self.isAvailable
        self.isAvailable = isAvailable
        guard isAvailable else {
            onOffline?()
            return
        }
        let previous = self.identity
        self.identity = identity
        guard NetworkIdentity.isNetworkChange(
            wasAvailable: wasAvailable, wasCellular: false, isCellular: false, previous: previous, current: identity
        ) else { return }
        onNetworkChange?(false)
    }

    // What the player, shared with the iPhone, asks of the check for the server's local address.
    let localServerURL: URL? = nil
    let isDetectingLocalServer = false
    var onLocalServerSettled: ((_ addressChanged: Bool, _ kindChanged: Bool) -> Void)?
    func switchAccount(to session: ServerSession?) {}
    func detectLocalServer() {}
    func forgetLocalServerAddress() {}
}
#else
/// Follows the network the app is on and where the server is on it: offline or online,
/// cellular or Wi-Fi, and on Wi-Fi whether the server answers at its own local address (局域网) or
/// only through the internet (外网 Wi-Fi). That picks the address songs stream from and their
/// quality. `PlayerController` rebuilds the stream on the changes this reports.
@MainActor
@Observable
final class PlaybackNetworkMonitor {
    /// Wi-Fi counts as 外网 Wi-Fi until the server answers at its local address (`localServerURL`).
    private(set) var kind: PlaybackNetworkKind = .wifi
    /// The server's own address on this network, while `kind` is `.localNetwork`.
    private(set) var localServerURL: URL?
    private(set) var isDetectingLocalServer = false
    @ObservationIgnored private(set) var isAvailable = true
    /// The Wi-Fi or wired network last seen, to tell joining another network from a routine path
    /// update on the same one.
    @ObservationIgnored private var identity: NetworkIdentity?
    /// The signed-in account, whose server the local check looks for.
    @ObservationIgnored private var session: ServerSession?
    @ObservationIgnored private var localServerDetection: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private let client = MusicClient()

    /// The network went away. Nothing can be checked or reconnected until one is back, and its
    /// return counts as a change.
    @ObservationIgnored var onOffline: (() -> Void)?
    /// Back online, or on another network; `isCellular` says which kind.
    @ObservationIgnored var onNetworkChange: ((_ isCellular: Bool) -> Void)?
    /// The local check's answer settled the network kind; says whether the address and the kind
    /// changed with it.
    @ObservationIgnored var onLocalServerSettled: ((_ addressChanged: Bool, _ kindChanged: Bool) -> Void)?

    /// Starts following the network. Path updates arrive on a queue of their own and are handled
    /// on the main actor.
    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isCellular = path.usesInterfaceType(.cellular)
                && !path.usesInterfaceType(.wifi)
                && !path.usesInterfaceType(.wiredEthernet)
            let isAvailable = path.status == .satisfied
            let identity = NetworkIdentity(path: path)
            Task { @MainActor in
                self?.handlePathUpdate(isAvailable: isAvailable, isCellular: isCellular, identity: identity)
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "PrivSong.network-path", qos: .utility))
    }

    /// Signed in to another account, or signed out: its server hasn't been found on this network.
    func switchAccount(to session: ServerSession?) {
        self.session = session
        localServerURL = nil
        if kind == .localNetwork {
            kind = .wifi
        }
    }

    /// Looks for the server at its own local address, after joining a Wi-Fi or wired network or
    /// signing in. Answering there makes the network 局域网: songs then stream from that address
    /// at the 局域网 quality. Otherwise it stays 外网 Wi-Fi.
    func detectLocalServer() {
        localServerDetection?.cancel()
        localServerDetection = nil
        guard kind != .cellular, isAvailable, let session else {
            setDetectingLocalServer(false)
            return
        }

        setDetectingLocalServer(true)
        localServerDetection = Task { [weak self, client] in
            // Path updates come in bursts while the interfaces settle.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let localURL = await client.reachableLocalAddress(for: session)
            // Whatever cancelled this check (a newer check, going offline) has taken over.
            guard !Task.isCancelled, let self else { return }
            self.localServerDetection = nil
            self.setDetectingLocalServer(false)
            guard self.session == session, self.kind != .cellular else { return }
            self.applyLocalServerDetection(localURL)
        }
    }

    /// The server stopped answering at its local address: songs go through its public address
    /// until a fresh check finds it there again.
    func forgetLocalServerAddress() {
        localServerURL = nil
    }

    private func handlePathUpdate(isAvailable: Bool, isCellular: Bool, identity: NetworkIdentity) {
        let wasAvailable = self.isAvailable
        let wasCellular = kind == .cellular
        self.isAvailable = isAvailable
        guard isAvailable else {
            // Offline: nothing can be checked or reconnected until a network is back, and its
            // return counts as a change below.
            cancelLocalServerDetection()
            onOffline?()
            return
        }

        let previousIdentity = self.identity
        self.identity = identity
        if isCellular {
            cancelLocalServerDetection()
            if localServerURL != nil { localServerURL = nil }
            if kind != .cellular { kind = .cellular }
        } else if wasCellular {
            // Off cellular: 外网 Wi-Fi until the local check finds the server.
            kind = .wifi
        }

        guard NetworkIdentity.isNetworkChange(
            wasAvailable: wasAvailable,
            wasCellular: wasCellular,
            isCellular: isCellular,
            previous: previousIdentity,
            current: identity
        ) else { return }
        onNetworkChange?(isCellular)
    }

    private func cancelLocalServerDetection() {
        localServerDetection?.cancel()
        localServerDetection = nil
        setDetectingLocalServer(false)
    }

    private func setDetectingLocalServer(_ value: Bool) {
        guard isDetectingLocalServer != value else { return }
        isDetectingLocalServer = value
    }

    /// Settles the network kind on the local check's answer; only a failed check downgrades
    /// 局域网 to 外网 Wi-Fi.
    private func applyLocalServerDetection(_ localURL: URL?) {
        let addressChanged = localServerURL != localURL
        if addressChanged {
            localServerURL = localURL
        }
        let kind: PlaybackNetworkKind = localURL == nil ? .wifi : .localNetwork
        let kindChanged = kind != self.kind
        if kindChanged {
            self.kind = kind
        }
        onLocalServerSettled?(addressChanged, kindChanged)
    }
}
#endif
