import Foundation

struct TmuxSession: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let windowCount: Int
    let isAttached: Bool
    let lastActivity: Date?

    static func parse(output: String) -> [TmuxSession] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> TmuxSession? in
                let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count >= 3 else { return nil }
                let name = String(parts[0]).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return nil }
                let windows = Int(parts[1]) ?? 1
                let attached = (Int(parts[2]) ?? 0) > 0
                let activity: Date?
                if parts.count >= 4, let ts = TimeInterval(parts[3]) {
                    activity = Date(timeIntervalSince1970: ts)
                } else {
                    activity = nil
                }
                return TmuxSession(
                    name: name,
                    windowCount: windows,
                    isAttached: attached,
                    lastActivity: activity
                )
            }
    }
}

struct TmuxPane: Identifiable, Hashable, Sendable {
    var id: String { paneID }
    let sessionName: String
    let windowIndex: Int
    let windowName: String
    let paneIndex: Int
    let paneID: String
    let currentCommand: String
    let currentPath: String
    let isActivePane: Bool
    let isActiveWindow: Bool

    var target: String { paneID }

    var shortPath: String {
        let components = currentPath.split(separator: "/")
        if components.count >= 2 {
            return "…/" + components.suffix(2).joined(separator: "/")
        }
        return currentPath
    }

    static func parse(output: String) -> [TmuxPane] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> TmuxPane? in
                let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count >= 9 else { return nil }
                let sessionName = String(parts[0]).trimmingCharacters(in: .whitespaces)
                let windowIndex = Int(parts[1]) ?? 0
                let windowName = String(parts[2]).trimmingCharacters(in: .whitespaces)
                let paneIndex = Int(parts[3]) ?? 0
                let paneID = String(parts[4]).trimmingCharacters(in: .whitespaces)
                let command = String(parts[5]).trimmingCharacters(in: .whitespaces)
                let path = String(parts[6]).trimmingCharacters(in: .whitespaces)
                let isActivePane = parts[7] == "1"
                let isActiveWindow = parts[8] == "1"
                guard !sessionName.isEmpty, !paneID.isEmpty else { return nil }
                return TmuxPane(
                    sessionName: sessionName,
                    windowIndex: windowIndex,
                    windowName: windowName,
                    paneIndex: paneIndex,
                    paneID: paneID,
                    currentCommand: command,
                    currentPath: path,
                    isActivePane: isActivePane,
                    isActiveWindow: isActiveWindow
                )
            }
    }
}
