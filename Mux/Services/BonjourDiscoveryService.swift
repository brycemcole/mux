import Foundation
import Network
import Observation

struct DiscoveredHost: Identifiable, Hashable, Sendable {
    var id: String { suggestedHostname }
    let name: String
    let type: String
    let domain: String
    var resolvedHost: String
    var port: Int
    var hasSSH: Bool = true

    var suggestedHostname: String {
        if !resolvedHost.isEmpty {
            return resolvedHost
        }
        return Self.sanitizeHostname(name)
    }

    nonisolated static func sanitizeHostname(_ raw: String) -> String {
        let lower = raw.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "- "))
        let filtered = lower.unicodeScalars.filter { allowed.contains($0) }
        let cleaned = String(String.UnicodeScalarView(filtered))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "-")
        return cleaned.isEmpty ? "host.local" : "\(cleaned).local"
    }
}

@Observable
final class BonjourDiscoveryService {
    var discoveredHosts: [DiscoveredHost] = []
    var isScanning: Bool = false

    private static let serviceTypes = [
        "_ssh._tcp",
        "_sftp-ssh._tcp",
        "_smb._tcp",
        "_device-info._tcp"
    ]

    private var browsers: [NWBrowser] = []
    private var resultsByType: [String: [DiscoveredHost]] = [:]
    private let queue = DispatchQueue(label: "com.brycecole.mux.bonjour")

    func start() {
        guard browsers.isEmpty else { return }
        isScanning = true

        for serviceType in Self.serviceTypes {
            let descriptor = NWBrowser.Descriptor.bonjour(type: serviceType, domain: "local.")
            let parameters = NWParameters()
            parameters.includePeerToPeer = true

            let browser = NWBrowser(for: descriptor, using: parameters)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                let hosts: [DiscoveredHost] = results.compactMap { result in
                    guard case .service(let name, let type, let domain, _) = result.endpoint else {
                        return nil
                    }
                    return DiscoveredHost(
                        name: name,
                        type: type,
                        domain: domain,
                        resolvedHost: DiscoveredHost.sanitizeHostname(name),
                        port: 22,
                        hasSSH: serviceType == "_ssh._tcp" || serviceType == "_sftp-ssh._tcp"
                    )
                }

                Task { @MainActor in
                    self?.updateResults(hosts, for: serviceType)
                }
            }

            browsers.append(browser)
            browser.start(queue: queue)
        }
    }

    func stop() {
        for browser in browsers {
            browser.cancel()
        }
        browsers.removeAll()
        resultsByType.removeAll()
        isScanning = false
    }

    func restart() {
        stop()
        start()
    }

    private func updateResults(_ hosts: [DiscoveredHost], for serviceType: String) {
        resultsByType[serviceType] = hosts
        var merged: [String: DiscoveredHost] = [:]
        // Iterate in reverse priority so _ssh._tcp wins over _smb._tcp / _device-info._tcp
        for type in Self.serviceTypes.reversed() {
            for host in resultsByType[type] ?? [] {
                merged[host.suggestedHostname] = host
            }
        }
        discoveredHosts = merged.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
