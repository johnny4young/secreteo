import Foundation
@testable import Polish
import XCTest

/// Only a host that is loopback as written counts as this Mac; nothing is resolved.
final class DataEgressDestinationScopeTests: XCTestCase {
    func testEverySpellingOfLoopbackIsThisMac() {
        for host in [
            "localhost", "LOCALHOST.", "a.localhost", "A.B.LocalHost.", "a-1.b2.localhost", "[::1]", "::1",
            "127.0.0.1", "127.1.2.3", "127.255.255.255"
        ] {
            XCTAssertEqual(DataEgressDestination.scope(forHost: host), .localDevice, host)
        }
    }

    func testAnythingElseMayLeaveThisMac() {
        let tooLongLabel = String(repeating: "a", count: 64) + ".localhost"
        for host in [
            "127.0.0.1.example.com", "128.0.0.1", "127.0.0", "127.0.0.256", "127.0.0.0.1", "127.0.0.x",
            "0127.0.0.1", "127.010.0.1", "127.00.00.01", "127.+0.+0.+1", "127.0.0.-0", "127.0.0.1.",
            "localhost..", ".localhost", "a..localhost", "foo.localhost..", "-a.localhost", "a-.localhost",
            "a_b.localhost", tooLongLabel, "[127.0.0.1]", "[localhost]", "::1.",
            "192.168.1.5", "10.0.0.1", "0.0.0.0", "::ffff:127.0.0.1", "[::ffff:127.0.0.1]", "::",
            "localhost.example.com", "notlocalhost", "ollama.local", "", ".", "[]"
        ] {
            XCTAssertEqual(DataEgressDestination.scope(forHost: host), .remote, host.isEmpty ? "empty host" : host)
        }
    }

    func testADestinationTakesItsScopeFromTheHostOfItsURL() throws {
        let scopes: [(String, DataEgressDestinationScope)] = [
            ("http://localhost:11434/v1", .localDevice),
            ("http://[::1]:11434/v1", .localDevice),
            ("https://user@127.0.0.1/v1?next=api.example.com", .localDevice),
            ("http://api.example.com/localhost", .remote),
            ("http://localhost@api.example.com/v1", .remote),
            ("file:///tmp/localhost", .remote),
            ("mailto:someone@localhost", .remote)
        ]
        for (text, scope) in scopes {
            let url = try XCTUnwrap(URL(string: text), text)
            XCTAssertEqual(DataEgressDestination(url: url).scope, scope, text)
        }
    }
}
