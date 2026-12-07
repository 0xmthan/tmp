import Foundation
import Testing
@testable import Tmp

/// Private items: left out of the listing at "/", not reachable by name, only
/// at /<token>/<name>.
struct PrivateLinkTests {
    let token = "Q7mZp2Xc9LwR4tYb8NvK1s"
    let site: Site

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "tmp-private-\(UUID().uuidString)")
        let folder = base.appending(path: "Secret stuff")
        try FileManager.default.createDirectory(at: folder.appending(path: "inner"), withIntermediateDirectories: true)
        try "plan".write(to: folder.appending(path: "plan.txt"), atomically: true, encoding: .utf8)
        try "deep".write(to: folder.appending(path: "inner/deep.txt"), atomically: true, encoding: .utf8)
        let open = base.appending(path: "open.txt")
        try "hi".write(to: open, atomically: true, encoding: .utf8)
        site = Site(urls: [open, folder], tokens: [folder.path(percentEncoded: false): token], showHidden: false)
    }

    func get(_ target: String) -> HTTPResponse {
        site.respond(HTTPRequest(method: "GET", target: target, headers: [:]))
    }

    func text(_ r: HTTPResponse) -> String {
        if case let .data(d) = r.body { return String(decoding: d, as: UTF8.self) }
        return ""
    }

    func header(_ r: HTTPResponse, _ name: String) -> String? {
        r.headers.first { $0.0.lowercased() == name.lowercased() }?.1
    }

    @Test func listingOnlyShowsPublicItems() {
        let top = text(get("/"))
        #expect(top.contains("open.txt"))
        #expect(!top.contains("Secret"))
        #expect(!top.contains(token))
    }

    @Test func privateItemIsNotReachableByName() {
        #expect(get("/Secret%20stuff/").status == 404)
        #expect(get("/Secret%20stuff/plan.txt").status == 404)
    }

    @Test func privateItemWorksWithItsToken() {
        let listing = get("/\(token)/Secret%20stuff/")
        #expect(listing.status == 200)
        #expect(text(listing).contains("plan.txt"))
        #expect(get("/\(token)/Secret%20stuff/plan.txt").status == 200)
        #expect(get("/\(token)/Secret%20stuff/inner/deep.txt").status == 200)
    }

    @Test func tokenAloneRedirectsToTheItem() {
        let r = get("/\(token)")
        #expect(r.status == 302)
        #expect(header(r, "Location") == "/\(token)/Secret%20stuff/")
    }

    @Test func wrongTokenOrNameIsNotFound() {
        #expect(get("/\(token.dropLast())x/Secret%20stuff/").status == 404)
        #expect(get("/\(token)/open.txt").status == 404)
        #expect(get("/\(token)/../Secret%20stuff/plan.txt").status == 404)
    }

    @Test func privateResponsesDontLeakTheLink() {
        let r = get("/\(token)/Secret%20stuff/plan.txt")
        #expect(header(r, "Referrer-Policy") == "no-referrer")
        #expect(header(r, "X-Robots-Tag") == "noindex, nofollow")
        #expect(header(get("/open.txt"), "Referrer-Policy") == nil)
    }

    @Test func privateTopHasNoWayUp() {
        #expect(!text(get("/\(token)/Secret%20stuff/")).contains(#"href="../""#))
        #expect(text(get("/\(token)/Secret%20stuff/inner/")).contains(#"href="../""#))
    }

    @Test func tokensAreLongAndRandom() {
        let a = AppModel.newToken(), b = AppModel.newToken()
        #expect(a.count == 22 && b.count == 22)
        #expect(a != b)
        #expect(a.allSatisfy { $0.isLetter || $0.isNumber })
    }
}
