import Testing
@testable import SuperSonicCore

@Suite struct PromptNotesTests {
    @Test func withoutNotesThePromptIsThePromptToTheLetter() {
        #expect(AgentPrompt.system(notes: "") == AgentPrompt.system)
        #expect(AgentPrompt.system(notes: "  \n ") == AgentPrompt.system)
    }

    @Test func notesComeLastUnderTheirOwnHeading() {
        let prompt = AgentPrompt.system(notes: "  Start the tool with build-it.\n")
        #expect(prompt.hasPrefix(AgentPrompt.system))
        #expect(prompt.hasSuffix("\n\nThe user's notes about this Mac. Rely on them:\nStart the tool with build-it."))
    }

    @Test func notesAreCutAtTheirLimit() {
        let prompt = AgentPrompt.system(notes: String(repeating: "x", count: 5000))
        #expect(prompt.count == AgentPrompt.system.count + "\n\nThe user's notes about this Mac. Rely on them:\n".count + AgentPrompt.notesLimit)
    }

    @Test func thePromptNamesTheNotesWhereItNeedsThem() {
        // The command for Claude Code can differ on a Mac: the prompt says the notes may give it.
        #expect(AgentPrompt.system.contains("unless the user's notes below give another"))
    }
}
