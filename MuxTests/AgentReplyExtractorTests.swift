import Testing
@testable import Mux

struct AgentReplyExtractorTests {
    private func reply(_ screen: String) -> String? {
        AgentReplyExtractor.latestReply(from: screen.components(separatedBy: "\n"))
    }

    @Test func agyReplyAfterThoughtIsExtracted() {
        let screen = """
        > fix the settings crash

        ○ Thought for 1m 5s (Initial stack overflo...)
        ● Ran 5 commands (+2 · HOME=/Users/bryceco...)

          Fixed the Settings crash, rebuilt, and
          reinstalled VaultApp on your iPhone.

          Cause

          Stack overflow in ContextSettingsView.

        ───────────────────────────────────────
        >
        ───────────────────────────────────────
        ? for shortcuts
        """
        #expect(reply(screen) == """
        Fixed the Settings crash, rebuilt, and
        reinstalled VaultApp on your iPhone.

        Cause

        Stack overflow in ContextSettingsView.
        """)
    }

    @Test func agyStillWorkingProducesNoNotification() {
        let screen = """
        > add a feature that logs each pick
        with a timestamp and score it against SPY
        over 1, 4 and 12 weeks.

        ○ Thought for 6m 8s (Concurrent build proc...)
        ● Ran 2 commands (ctrl+o to expand)

        ───────
        >
        ───────
        ? for shortcuts
        """
        #expect(reply(screen) == nil)
    }

    @Test func claudeMarkerReplyIsExtracted() {
        let screen = """
        > hi

        ⏺ Here is the answer.
          Second line.

        ✻ Worked for 3s

        ───────
        ❯
        ───────
        """
        #expect(reply(screen) == "Here is the answer.\nSecond line.")
    }

    @Test func claudeToolOutputIsNotTreatedAsReply() {
        let screen = """
        > run it

        ⏺ The build is starting.

        ⏺ Bash(make)
          ⎿  ok

        ───────
        ❯
        ───────
        """
        #expect(reply(screen) == "The build is starting.")
    }
}
