import Testing

struct QuitRegression {
    @Test @MainActor static func quitWaitsForAllWindows() {
        var replies = 0
        let idle = SaveActivity.deferQuitIfBusy { replies += 1 }
        #expect(!idle)
        SaveActivity.begin()
        SaveActivity.begin()
        let deferred = SaveActivity.deferQuitIfBusy { replies += 1 }
        #expect(deferred)
        SaveActivity.end()
        #expect(replies == 0)
        SaveActivity.end()
        #expect(replies == 1)
        let finished = SaveActivity.deferQuitIfBusy { replies += 1 }
        #expect(!finished)
    }
}
