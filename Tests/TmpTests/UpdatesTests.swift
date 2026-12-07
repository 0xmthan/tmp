import Testing
@testable import Tmp

@Test func comparesReleaseVersions() {
    #expect(Updates.isNewer("v0.2.0", than: "0.1.0"))
    #expect(Updates.isNewer("0.1.1", than: "0.1"))
    #expect(Updates.isNewer("v1.10.0", than: "1.9.2"))
    #expect(!Updates.isNewer("v0.1.0", than: "0.1.0"))
    #expect(!Updates.isNewer("0.1", than: "0.1.0"))
    #expect(!Updates.isNewer("v0.0.9", than: "0.1.0"))
    #expect(!Updates.isNewer("v0.1.0-beta", than: "0.1.0"))
}
