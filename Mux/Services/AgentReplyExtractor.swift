import Foundation

enum AgentReplyExtractor {
    private static let replyMarkers: Set<Character> = ["⏺", "●", "✦", "•"]
    private static let boxEdgeSet = CharacterSet(charactersIn: "│┃║ ")
    private static let toolCallRegex = try? NSRegularExpression(pattern: #"^[A-Z][\w .:-]{0,40}\("#)
    private static let toolPrefixes = [
        "ran ", "explored", "edited", "read ", "updated plan", "waited", "called", "searched",
        "listed", "wrote ", "running ", "searching", "reading"
    ]

    static func latestReply(from rawLines: [String], maxLines: Int = 80, maxCharacters: Int = 4000) -> String? {
        let lines = rawLines.map { trimTrailing($0) }
        guard !lines.isEmpty else { return nil }

        if let approval = approvalRequest(in: lines) {
            return approval
        }

        let end = inputBoxStart(in: lines) ?? lines.count
        let body = Array(lines[..<end])

        let lastPrompt = body.lastIndex(where: isUserPromptLine) ?? -1
        let searchStart = lastPrompt + 1
        guard searchStart < body.count else { return nil }

        var tail = body.count
        while tail > searchStart {
            let line = body[tail - 1]
            if line.trimmingCharacters(in: .whitespaces).isEmpty || isCompletionLine(line) { tail -= 1 } else { break }
        }
        guard tail > searchStart else { return nil }

        var blockStart = tail
        while blockStart > searchStart {
            let line = body[blockStart - 1]
            if let first = line.first, !first.isWhitespace { break }
            blockStart -= 1
        }

        var reply: [String]?
        if blockStart > searchStart, let text = markerText(body[blockStart - 1]), !isToolCall(text) {
            reply = collectBlock(from: blockStart - 1, in: Array(body[..<tail]), firstLineText: text)
        } else {
            let trailing = body[blockStart..<tail].map { deindent($0) }
            let firstContent = trailing.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?
                .trimmingCharacters(in: .whitespaces)
            if let firstContent, !firstContent.hasPrefix("⎿"), trailing.contains(where: { isContentLine($0) }) {
                reply = trailing
            } else if let index = (searchStart..<tail).reversed().first(where: { i in
                markerText(body[i]).map { !isToolCall($0) } ?? false
            }), let text = markerText(body[index]) {
                reply = collectBlock(from: index, in: Array(body[..<tail]), firstLineText: text)
            } else if !body[searchStart..<tail].contains(where: isActivityLine) {
                let fallback = body[searchStart..<tail]
                    .map { stripBoxEdges($0) }
                    .filter { isContentLine($0) }
                reply = Array(fallback.suffix(12))
            }
        }

        guard var result = reply else { return nil }
        while let last = result.last, last.trimmingCharacters(in: .whitespaces).isEmpty { result.removeLast() }
        while let first = result.first, first.trimmingCharacters(in: .whitespaces).isEmpty { result.removeFirst() }
        if result.count > maxLines {
            result = Array(result.prefix(maxLines)) + ["…"]
        }
        let text = result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count > maxCharacters ? String(text.prefix(maxCharacters)) + "…" : text
    }

    private static func collectBlock(from start: Int, in body: [String], firstLineText: String) -> [String] {
        var block = [firstLineText]
        var i = start + 1
        while i < body.count {
            let line = body[i]
            if let first = line.first, !first.isWhitespace {
                if markerText(line) != nil || isCompletionLine(line) || isPureRule(line) { break }
            }
            block.append(deindent(line))
            i += 1
        }
        return block
    }

    private static func inputBoxStart(in lines: [String]) -> Int? {
        let window = max(lines.count - 14, 0)
        guard let promptIndex = (window..<lines.count).reversed().first(where: { isInputPromptLine(lines[$0]) }) else {
            return nil
        }
        var cut = promptIndex
        var i = promptIndex - 1
        while i >= max(promptIndex - 3, 0) {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if isPureRule(trimmed) || trimmed.hasPrefix("╭") || trimmed.hasPrefix("┌") {
                cut = i
                break
            }
            if !trimmed.isEmpty && !trimmed.hasPrefix("│") { break }
            i -= 1
        }
        return cut
    }

    private static func approvalRequest(in body: [String]) -> String? {
        let tail = body.suffix(14).map { stripBoxEdges($0) }
        guard let question = tail.last(where: { line in
            let lower = line.lowercased()
            return lower.contains("do you want to") || lower.contains("allow this") || lower.hasPrefix("approve")
        }) else { return nil }
        let toolLine = body.reversed().compactMap { markerText($0) }.first(where: isToolCall)
        return [toolLine, question].compactMap { $0 }.joined(separator: "\n")
    }

    private static func isInputPromptLine(_ line: String) -> Bool {
        let trimmed = stripBoxEdges(line)
        return trimmed == ">" || trimmed == "❯" || trimmed == "›"
            || trimmed.hasPrefix("> ") || trimmed.hasPrefix("❯ ") || trimmed.hasPrefix("› ")
    }

    private static func isUserPromptLine(_ line: String) -> Bool {
        guard let first = line.first, first == ">" || first == "❯" || first == "›" else { return false }
        return true
    }

    private static func markerText(_ line: String) -> String? {
        guard let first = line.first, replyMarkers.contains(first) else { return nil }
        return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    private static func isActivityLine(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return replyMarkers.contains(first) || "○◦▸▹…".contains(first) || isCompletionLine(line)
    }

    private static func isToolCall(_ text: String) -> Bool {
        let lower = text.lowercased()
        if toolPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        guard let regex = toolCallRegex else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func isCompletionLine(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return "✻✽✶✢✳·*".contains(first)
    }

    private static func isPureRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else { return false }
        return trimmed.allSatisfy { "─━═-╌┄".contains($0) }
    }

    private static func isContentLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, !isPureRule(trimmed) else { return false }
        if trimmed.allSatisfy({ "─━│┃┌┐└┘├┤┬┴┼╭╮╯╰═║╔╗╚╝ ".contains($0) }) { return false }
        let blockElements = trimmed.unicodeScalars.filter { (0x2580...0x259F).contains($0.value) }.count
        if blockElements * 2 >= trimmed.unicodeScalars.count { return false }
        let lower = trimmed.lowercased()
        let chrome = ["? for shortcuts", "shift+tab", "esc to interrupt", "ctrl+c to", "ctrl+o to expand", "bypass permissions", "auto-accept"]
        return !chrome.contains(where: { lower.contains($0) })
    }

    private static func deindent(_ line: String) -> String {
        line.hasPrefix("  ") ? String(line.dropFirst(2)) : line
    }

    private static func stripBoxEdges(_ line: String) -> String {
        line.trimmingCharacters(in: boxEdgeSet)
    }

    private static func trimTrailing(_ line: String) -> String {
        var s = Substring(line)
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return String(s)
    }
}
