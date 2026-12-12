import XCTest
@testable import RepoSync

final class RemoteAddressTests: XCTestCase {
    func testTheOwnerAndNameAreReplacedAndTheStyleKept() {
        let to = { (remote: String) in RemoteAddress.replacing(remote, owner: "acme-web", name: "core-api") }
        XCTAssertEqual(to("https://github.com/acme-web/api.git"), "https://github.com/acme-web/core-api.git")
        XCTAssertEqual(to("https://github.com/acme-web/api"), "https://github.com/acme-web/core-api")
        XCTAssertEqual(to("git@github.com:acme-web/api.git"), "git@github.com:acme-web/core-api.git")
        XCTAssertEqual(to("ssh://git@github.com/old-org/api.git"), "ssh://git@github.com/acme-web/core-api.git")
        XCTAssertEqual(to("git@github.com-work:old-org/api.git"), "git@github.com-work:acme-web/core-api.git")
        XCTAssertNil(to("https://example.com/acme-web/api.git"))
    }
}
