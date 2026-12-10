import Testing
@testable import BenchCore

@Test func modelsLiveOutsideICloud() {
    #expect(Paths.models.path.hasSuffix("Library/Application Support/VozMeet2/Models"))
    #expect(!Paths.models.path.contains("Mobile Documents"))
}
