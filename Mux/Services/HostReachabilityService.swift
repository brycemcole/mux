import Foundation
import Network
import Observation
import os

enum HostReachability: Equatable, Sendable {
    case unknown
    case checking
    case reachable(latencyMs: Int)
    case unreachable

    var isReachable: Bool {
        if case .reachable = self { return true }
        return false
    }
}

@Observable
final class HostReachabilityService {
    var statusByDeviceID: [UUID: HostReachability] = [:]

    private let probeQueue = DispatchQueue(label: "com.brycecole.mux.reachability", qos: .utility)
    private var probeTask: Task<Void, Never>?

    func refresh(devices: [Device]) {
        probeTask?.cancel()
        guard !devices.isEmpty else { return }

        for device in devices {
            if statusByDeviceID[device.id] == nil {
                statusByDeviceID[device.id] = .checking
            }
        }

        probeTask = Task { [weak self] in
            await withTaskGroup(of: (UUID, HostReachability).self) { group in
                for device in devices {
                    group.addTask {
                        let status = await Self.probe(
                            host: device.host.trimmingCharacters(in: .whitespacesAndNewlines),
                            port: device.port,
                            queue: self?.probeQueue ?? .global(qos: .utility)
                        )
                        return (device.id, status)
                    }
                }
                for await (id, status) in group {
                    guard !Task.isCancelled else { break }
                    self?.statusByDeviceID[id] = status
                }
            }
        }
    }

    private nonisolated static func probe(
        host: String,
        port: Int,
        queue: DispatchQueue
    ) async -> HostReachability {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            return .unreachable
        }

        let start = ContinuousClock.now
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                struct ProbeState {
                    var finished = false
                    var timeoutTask: Task<Void, Never>?
                }
                let state = OSAllocatedUnfairLock(initialState: ProbeState())

                @Sendable func finish(_ result: HostReachability) {
                    let resultBox = state.withLock { box -> (shouldResume: Bool, timeoutTask: Task<Void, Never>?) in
                        guard !box.finished else { return (false, nil) }
                        box.finished = true
                        let task = box.timeoutTask
                        box.timeoutTask = nil
                        return (true, task)
                    }
                    guard resultBox.shouldResume else { return }
                    resultBox.timeoutTask?.cancel()
                    connection.cancel()
                    continuation.resume(returning: result)
                }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let elapsed = ContinuousClock.now - start
                        let ms = max(1, Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
                        finish(.reachable(latencyMs: ms))
                    case .failed, .cancelled:
                        finish(.unreachable)
                    default:
                        break
                    }
                }

                let timeoutTask = Task {
                    try? await Task.sleep(for: .seconds(3))
                    finish(.unreachable)
                }
                let alreadyFinished = state.withLock { box -> Bool in
                    if box.finished { return true }
                    box.timeoutTask = timeoutTask
                    return false
                }
                if alreadyFinished {
                    timeoutTask.cancel()
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }
}
