import AppKit
import SyncFoldrCore

/// A place a job can sync to, found without typing: a Bonjour SMB or SFTP server on the
/// local network, or a network share or external disk already mounted in /Volumes.
struct NearbyPlace: Identifiable, Hashable {
    enum Kind { case smb, sftp, volume }
    let kind: Kind
    let name: String
    /// Host name for smb/sftp, mount path for volume.
    let address: String
    let detail: String
    var id: String { "\(kind)|\(address)" }

    var symbol: String {
        switch kind {
        case .smb: return "server.rack"
        case .sftp: return "terminal"
        case .volume: return "externaldrive"
        }
    }
}

/// Browses Bonjour while the destination form is open. NetService callbacks arrive on the
/// main run loop, where `start()` schedules them.
@MainActor
final class NearbyBrowser: NSObject, ObservableObject {
    @Published private(set) var places: [NearbyPlace] = []

    private var browsers: [NetServiceBrowser] = []
    private var resolving: [NetService] = []
    private var servers: [NearbyPlace] = []
    private var volumes: [NearbyPlace] = []
    private var mountObservers: [NSObjectProtocol] = []

    func start() {
        guard browsers.isEmpty else { return }
        for type in ["_smb._tcp.", "_sftp-ssh._tcp."] {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: type, inDomain: "local.")
            browsers.append(browser)
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            mountObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVolumes() }
            })
        }
        refreshVolumes()
    }

    func stop() {
        browsers.forEach { $0.stop() }
        resolving.forEach { $0.stop() }
        browsers = []
        resolving = []
        mountObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        mountObservers = []
    }

    private func refreshVolumes() {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsLocalKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url in
            // Only Finder-visible mounts; SyncFoldr's own private SMB mounts live elsewhere.
            guard url.path.hasPrefix("/Volumes/"), let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let isNetwork = values.volumeIsLocal == false
            guard isNetwork || values.volumeIsInternal == false else { return nil }
            return NearbyPlace(kind: .volume, name: values.volumeLocalizedName ?? url.lastPathComponent,
                               address: url.path, detail: isNetwork ? "Mounted share" : "External disk")
        }
        publish()
    }

    private func publish() {
        places = servers.sorted { ($0.name, $0.detail) < ($1.name, $1.detail) } + volumes.sorted { $0.name < $1.name }
    }

    fileprivate func found(_ service: NetService) {
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    fileprivate func resolved(_ service: NetService) {
        resolving.removeAll { $0 === service }
        // Prefer the IPv4 address: .local lookups can stall ~5 s per connection on old NAS firmware.
        guard var host = Self.ipv4(service.addresses ?? []) ?? service.hostName else { return }
        if host.hasSuffix(".") { host.removeLast() }
        let kind: NearbyPlace.Kind = service.type.hasPrefix("_smb") ? .smb : .sftp
        let place = NearbyPlace(kind: kind, name: service.name, address: host, detail: kind == .smb ? "SMB" : "SFTP")
        guard !servers.contains(place) else { return }
        servers.append(place)
        publish()
    }

    /// First IPv4 address from Bonjour's sockaddr blobs, as dotted text.
    static func ipv4(_ addresses: [Data]) -> String? {
        for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
            let sin = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard sin.sin_family == sa_family_t(AF_INET) else { continue }
            var addr = sin.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil { return String(cString: buffer) }
        }
        return nil
    }

    fileprivate func removed(_ service: NetService) {
        servers.removeAll { $0.name == service.name && ($0.kind == .smb) == service.type.hasPrefix("_smb") }
        publish()
    }
}

extension NearbyBrowser: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { found(service) }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { removed(service) }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { resolved(sender) }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated { resolving.removeAll { $0 === sender } }
    }
}
