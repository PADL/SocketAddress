//
// Copyright (c) 2026 PADL Software Pty Ltd
//
// Licensed under the Apache License, Version 2.0 (the License);
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an 'AS IS' BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

@testable import SocketAddress
import SystemPackage
import XCTest
#if canImport(WinSDK)
import WinSDK
#endif

final class IPAddressClassificationTests: XCTestCase {
  private func inet(_ address: String) throws -> sockaddr_in {
    try sockaddr_in(family: sa_family_t(AF_INET), presentationAddress: address)
  }

  private func inet6(_ address: String) throws -> sockaddr_in6 {
    try sockaddr_in6(family: sa_family_t(AF_INET6), presentationAddress: address)
  }

  func testIPv4Classification() throws {
    XCTAssertTrue(try inet("0.0.0.0").isUnspecified)
    XCTAssertFalse(try inet("192.0.2.1").isUnspecified)

    for loopback in ["127.0.0.1", "127.1.2.3"] {
      XCTAssertTrue(try inet(loopback).isLoopback, loopback)
    }
    XCTAssertFalse(try inet("192.0.2.1").isLoopback)
    XCTAssertFalse(try inet("128.0.0.1").isLoopback)

    XCTAssertTrue(try inet("169.254.10.1").isLinkLocal)
    XCTAssertFalse(try inet("169.253.10.1").isLinkLocal)
    XCTAssertFalse(try inet("192.0.2.1").isLinkLocal)

    XCTAssertTrue(try inet("224.0.0.1").isMulticast)
    XCTAssertTrue(try inet("239.255.255.250").isMulticast)
    XCTAssertFalse(try inet("240.0.0.1").isMulticast)
    XCTAssertFalse(try inet("192.0.2.1").isMulticast)
  }

  func testIPv6Classification() throws {
    XCTAssertTrue(try inet6("::").isUnspecified)
    XCTAssertTrue(try inet6("0:0:0:0:0:0:0:0").isUnspecified)
    XCTAssertFalse(try inet6("::1").isUnspecified)

    XCTAssertTrue(try inet6("::1").isLoopback)
    XCTAssertTrue(try inet6("0:0:0:0:0:0:0:1").isLoopback)
    XCTAssertFalse(try inet6("::2").isLoopback)
    XCTAssertFalse(try inet6("2001:db8::1").isLoopback)
    // an IPv4-mapped loopback address is IPv4's to classify
    XCTAssertFalse(try inet6("::ffff:127.0.0.1").isLoopback)
    XCTAssertEqual(try inet6("::ffff:127.0.0.1").ipv4Mapped?.isLoopback, true)

    for linkLocal in ["fe80::1", "FE80::1", "febf::1"] {
      XCTAssertTrue(try inet6(linkLocal).isLinkLocal, linkLocal)
    }
    XCTAssertFalse(try inet6("fec0::1").isLinkLocal)
    XCTAssertFalse(try inet6("2001:db8::1").isLinkLocal)

    XCTAssertTrue(try inet6("ff02::1").isMulticast)
    XCTAssertFalse(try inet6("2001:db8::1").isMulticast)
  }

  func testIPv4MappedAddresses() throws {
    let mapped = try inet6("::ffff:192.0.2.1")
    XCTAssertTrue(mapped.isIPv4Mapped)
    let ipv4 = try XCTUnwrap(mapped.ipv4Mapped)
    var sin = sockaddr_in()
    sin.sin_family = sa_family_t(AF_INET)
    sin.sin_addr = ipv4
    XCTAssertEqual(try sin.presentationAddressNoPort, "192.0.2.1")

    for other in ["::1", "2001:db8::1", "::192.0.2.1", "::fffe:192.0.2.1"] {
      XCTAssertFalse(try inet6(other).isIPv4Mapped, other)
      XCTAssertNil(try inet6(other).ipv4Mapped, other)
    }
  }

  func testStorageClassifiesEitherFamily() throws {
    XCTAssertTrue(try inet("127.0.0.1").asStorage().isLoopback)
    XCTAssertTrue(try inet6("::1").asStorage().isLoopback)
    XCTAssertTrue(try inet6("fe80::1").asStorage().isLinkLocal)
    XCTAssertTrue(try inet("0.0.0.0").asStorage().isUnspecified)
    XCTAssertTrue(try inet6("ff02::1").asStorage().isMulticast)

    let local = try sockaddr_un(
      family: sa_family_t(AF_LOCAL),
      presentationAddress: "/tmp/test.sock"
    )
    let storage = local.asStorage()
    XCTAssertFalse(storage.isLoopback)
    XCTAssertFalse(storage.isUnspecified)
  }

  func testAnAddressOnlyIdentityIgnoresSpellingPortAndScope() throws {
    let spellings: [(any SocketAddress, any SocketAddress)] = try [
      (inet("192.0.2.1:80"), inet("192.0.2.1:65000")),
      (inet6("[::1]:80"), inet6("0:0:0:0:0:0:0:1")),
      (inet6("[2001:db8::5]:8080"), inet6("2001:DB8:0:0:0:0:0:5")),
    ]
    for (one, other) in spellings {
      let lhs = try AnySocketAddress(ipAddressFor: one)
      let rhs = try AnySocketAddress(ipAddressFor: other)
      XCTAssertEqual(lhs, rhs)
      XCTAssertEqual(Set([lhs, rhs]).count, 1)
      XCTAssertEqual(try lhs.port, 0)
    }

    var scoped = try inet6("[fe80::1]:80")
    scoped.sin6_scope_id = 2
    scoped.sin6_flowinfo = 0x1234
    XCTAssertEqual(
      try AnySocketAddress(ipAddressFor: scoped),
      try AnySocketAddress(ipAddressFor: inet6("fe80::1"))
    )

    XCTAssertNotEqual(
      try AnySocketAddress(ipAddressFor: inet("192.0.2.1")),
      try AnySocketAddress(ipAddressFor: inet("192.0.2.2"))
    )
    // an IPv4-mapped address is an IPv6 address
    XCTAssertNotEqual(
      try AnySocketAddress(ipAddressFor: inet("192.0.2.1")),
      try AnySocketAddress(ipAddressFor: inet6("::ffff:192.0.2.1"))
    )
    XCTAssertEqual(
      try AnySocketAddress(ipAddressFor: inet6("[2001:db8::5]:8080")).presentationAddressNoPort,
      "2001:db8::5"
    )
  }

  func testAnAddressOnlyIdentityNeedsAnIPAddress() throws {
    let local = try sockaddr_un(
      family: sa_family_t(AF_LOCAL),
      presentationAddress: "/tmp/test.sock"
    )
    XCTAssertThrowsError(try AnySocketAddress(ipAddressFor: local))
  }

  func testStorageForwardsIPv4Mapping() throws {
    let mapped = try inet6("::ffff:192.0.2.1").asStorage()
    XCTAssertTrue(mapped.isIPv4Mapped)
    XCTAssertEqual(mapped.ipv4Mapped?.isLoopback, false)
    XCTAssertEqual(try inet6("::ffff:127.0.0.1").asStorage().ipv4Mapped?.isLoopback, true)
    XCTAssertFalse(try inet6("2001:db8::1").asStorage().isIPv4Mapped)
    XCTAssertNil(try inet6("2001:db8::1").asStorage().ipv4Mapped)
    XCTAssertFalse(try inet("192.0.2.1").asStorage().isIPv4Mapped)
    XCTAssertNil(try inet("192.0.2.1").asStorage().ipv4Mapped)
  }
}
