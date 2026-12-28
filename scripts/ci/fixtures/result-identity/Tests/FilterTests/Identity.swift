import Testing
struct Same {
    @Test func ok() {}
    @Test(.disabled("qualification")) func skipped() {}
    @Test(arguments: [true, false]) func parameter(value: Bool) { #expect(value) }
}
