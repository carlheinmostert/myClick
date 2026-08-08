// MyClickTests/ABRig/ABTestConfigTests.swift
//
// A-B rig — Task B2. ABTestConfig is a PURE parser over an injected [String] (never reads
// ProcessInfo itself except in fromLaunchArguments()), so these are ordinary unit tests: no
// process launch, no simulator state, no network.

import XCTest
@testable import MyClick

final class ABTestConfigTests: XCTestCase {
    func test_parsesAdminWorldBuild() {
        let c = ABTestConfig.parse([
            "-ABTestAccount", "A", "-ABTestTokenHash", "abc123",
            "-ABBuildWorld", "-ABRole", "admin",
            "-ABClickName", "AB Rig Click", "-ABPersonName", "lauren",
            "-ABPeerEmail", "b@ab.test"])
        XCTAssertEqual(c?.account, .a)
        XCTAssertEqual(c?.tokenHash, "abc123")
        XCTAssertTrue(c?.buildWorld == true)
        XCTAssertEqual(c?.role, .admin)
        XCTAssertEqual(c?.clickName, "AB Rig Click")
        XCTAssertEqual(c?.personName, "lauren")
        XCTAssertEqual(c?.peerEmail, "b@ab.test")
        XCTAssertNil(c?.importFixture)
    }

    func test_parsesMemberImport_noBuildWorld() {
        let c = ABTestConfig.parse([
            "-ABTestAccount", "B", "-ABTestTokenHash", "z9",
            "-ABRole", "member", "-ABImportFixture", "IMG_1844.HEIC"])
        XCTAssertEqual(c?.account, .b)
        XCTAssertEqual(c?.role, .member)
        XCTAssertFalse(c?.buildWorld == true)
        XCTAssertEqual(c?.importFixture, "IMG_1844.HEIC")
    }

    func test_nilWhenNoAccountOrNoTokenHash() {
        XCTAssertNil(ABTestConfig.parse(["-ABRole", "admin"]))                       // no account
        XCTAssertNil(ABTestConfig.parse(["-ABTestAccount", "A"]))                    // no token hash
        XCTAssertNil(ABTestConfig.parse([]))                                         // nothing
    }

    func test_roleDefaultsToMemberWhenAbsent() {
        let c = ABTestConfig.parse(["-ABTestAccount", "A", "-ABTestTokenHash", "t"])
        XCTAssertEqual(c?.role, .member)
    }

    func test_parsesRekeyFlag() {
        // parse() still requires the load-bearing pair (account + token hash) to return non-nil, so
        // -ABRekey rides alongside them exactly as the A-only rekey relaunch carries it.
        let c = ABTestConfig.parse([
            "-ABTestAccount", "A", "-ABTestTokenHash", "t",
            "-ABRole", "admin", "-ABRekey"])
        XCTAssertTrue(c?.rekey == true)
    }

    func test_rekeyDefaultsFalseWhenAbsent() {
        let c = ABTestConfig.parse(["-ABTestAccount", "A", "-ABTestTokenHash", "t"])
        XCTAssertFalse(c?.rekey == true)
    }
}
