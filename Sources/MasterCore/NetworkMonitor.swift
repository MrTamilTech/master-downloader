import Foundation
import Network
import SystemConfiguration

/// Watches every usable network (Wi-Fi, Ethernet, iPhone USB, …) so a download can use them together.
public final class NetworkMonitor: @unchecked Sendable {
    public static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "masterdl.netmon")
    private let state = Locked<[String: NWInterface]>([:])
    private let names = Locked<[String: String]>([:])
    public var onChange: (@Sendable ([NetworkInterfaceInfo]) -> Void)?

    private init() {
        refreshDisplayNames()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            var map: [String: NWInterface] = [:]
            for i in path.availableInterfaces where Self.usable(i) {
                map[i.name] = i
            }
            self.state.set(map)
            self.refreshDisplayNames()
            self.onChange?(self.interfaces())
        }
        monitor.start(queue: queue)
    }

    static func usable(_ i: NWInterface) -> Bool {
        switch i.type {
        case .wifi, .wiredEthernet, .cellular: return true
        case .other: return i.name.hasPrefix("en")
        default: return false
        }
    }

    private func refreshDisplayNames() {
        var map: [String: String] = [:]
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for iface in all {
                if let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
                   let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? {
                    map[bsd] = name
                }
            }
        }
        names.set(map)
    }

    /// IPv4/IPv6 addresses per interface (link-local excluded).
    public static func addresses() -> [String: [String]] {
        var out: [String: [String]] = [:]
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr else { continue }
            let family = sa.pointee.sa_family
            guard family == UInt8(AF_INET) || family == UInt8(AF_INET6) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(family == UInt8(AF_INET) ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addr = String(cString: host)
            if addr.hasPrefix("fe80") || addr.hasPrefix("169.254.") { continue }
            let name = String(cString: cur.pointee.ifa_name)
            out[name, default: []].append(addr)
        }
        // IPv4 first: shorter and what people recognise.
        return out.mapValues { $0.sorted { ($0.contains(":") ? 1 : 0) < ($1.contains(":") ? 1 : 0) } }
    }

    public func nwInterface(_ name: String) -> NWInterface? { state.get()[name] }

    public func interfaces() -> [NetworkInterfaceInfo] {
        let settings = SettingsStore.shared.current
        let addrs = Self.addresses()
        let dn = names.get()
        return state.get().values
            .filter { !(addrs[$0.name] ?? []).isEmpty }
            .sorted { ($0.type == .wiredEthernet ? 0 : 1, $0.name) < ($1.type == .wiredEthernet ? 0 : 1, $1.name) }
            .map { i in
                let type: String = switch i.type {
                case .wifi: "wifi"
                case .wiredEthernet: "ethernet"
                case .cellular: "cellular"
                default: "other"
                }
                var display = dn[i.name] ?? i.name
                if display.lowercased().contains("iphone") { display = "iPhone USB" }
                else if type == "ethernet" && !display.lowercased().contains("ethernet") && !display.lowercased().contains("thunderbolt") {
                    display = "USB Ethernet"
                }
                return NetworkInterfaceInfo(name: i.name, displayName: display, type: type,
                                            addresses: addrs[i.name] ?? [], enabled: settings.isNetworkEnabled(i.name),
                                            reachable: true)
            }
    }

    /// The interfaces a download may use right now.
    public func activeInterfaces() -> [NWInterface] {
        let settings = SettingsStore.shared.current
        var infos = interfaces().filter { $0.enabled }
        // A network that used up its monthly data cap is treated as disabled for new streams (unless it is the only one).
        let underCap = infos.filter { !DataCap.shared.capReached($0.name) }
        if !underCap.isEmpty { infos = underCap }
        let map = state.get()
        let list = infos.compactMap { map[$0.name] }
        if !settings.multiNetwork { return Array(list.prefix(1)) }
        return list
    }
}
