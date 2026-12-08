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

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#endif
import SystemPackage

// The classifications below read the address's bytes in network order rather than its
// fields, whose spelling differs between platforms (`s_addr`, Winsock's `S_un`).

public extension in_addr {
  /// The address's four bytes, most significant first.
  private var octets: (UInt8, UInt8, UInt8, UInt8) {
    withUnsafeBytes(of: self) { ($0[0], $0[1], $0[2], $0[3]) }
  }

  /// 0.0.0.0, the address a wildcard listener is bound to.
  var isUnspecified: Bool {
    octets == (0, 0, 0, 0)
  }

  /// 127.0.0.0/8 (RFC 1122 section 3.2.1.3).
  var isLoopback: Bool {
    octets.0 == 127
  }

  /// 169.254.0.0/16 (RFC 3927).
  var isLinkLocal: Bool {
    octets.0 == 169 && octets.1 == 254
  }

  /// 224.0.0.0/4 (RFC 5771).
  var isMulticast: Bool {
    octets.0 & 0xF0 == 0xE0
  }
}

public extension in6_addr {
  /// The address's sixteen bytes, most significant first.
  private var octets: [UInt8] {
    withUnsafeBytes(of: self) { Array($0.prefix(16)) }
  }

  /// ::, the address a wildcard listener is bound to.
  var isUnspecified: Bool {
    octets.allSatisfy { $0 == 0 }
  }

  /// ::1 (RFC 4291 section 2.5.3). An IPv4-mapped loopback address is not; see `ipv4Mapped`.
  var isLoopback: Bool {
    let octets = octets
    return octets.prefix(15).allSatisfy { $0 == 0 } && octets[15] == 1
  }

  /// fe80::/10 (RFC 4291 section 2.5.6), which means nothing without a scope.
  var isLinkLocal: Bool {
    let octets = octets
    return octets[0] == 0xFE && octets[1] & 0xC0 == 0x80
  }

  /// ff00::/8 (RFC 4291 section 2.7).
  var isMulticast: Bool {
    octets[0] == 0xFF
  }

  /// ::ffff:0:0/96, an IPv4 address in IPv6 form (RFC 4291 section 2.5.5.2).
  var isIPv4Mapped: Bool {
    let octets = octets
    return octets.prefix(10).allSatisfy { $0 == 0 } && octets[10] == 0xFF && octets[11] == 0xFF
  }

  /// The IPv4 address an IPv4-mapped address carries; nil if it is not one.
  var ipv4Mapped: in_addr? {
    guard isIPv4Mapped else { return nil }
    var address = in_addr()
    let octets = octets
    withUnsafeMutableBytes(of: &address) {
      for index in 0..<4 {
        $0[index] = octets[12 + index]
      }
    }
    return address
  }
}

public extension sockaddr_in {
  /// `sin_addr.isUnspecified`
  var isUnspecified: Bool {
    sin_addr.isUnspecified
  }

  /// `sin_addr.isLoopback`
  var isLoopback: Bool {
    sin_addr.isLoopback
  }

  /// `sin_addr.isLinkLocal`
  var isLinkLocal: Bool {
    sin_addr.isLinkLocal
  }

  /// `sin_addr.isMulticast`
  var isMulticast: Bool {
    sin_addr.isMulticast
  }
}

public extension sockaddr_in6 {
  /// `sin6_addr.isUnspecified`
  var isUnspecified: Bool {
    sin6_addr.isUnspecified
  }

  /// `sin6_addr.isLoopback`
  var isLoopback: Bool {
    sin6_addr.isLoopback
  }

  /// `sin6_addr.isLinkLocal`
  var isLinkLocal: Bool {
    sin6_addr.isLinkLocal
  }

  /// `sin6_addr.isMulticast`
  var isMulticast: Bool {
    sin6_addr.isMulticast
  }

  /// `sin6_addr.isIPv4Mapped`
  var isIPv4Mapped: Bool {
    sin6_addr.isIPv4Mapped
  }

  /// `sin6_addr.ipv4Mapped`
  var ipv4Mapped: in_addr? {
    sin6_addr.ipv4Mapped
  }
}

public extension sockaddr_storage {
  /// Whether this holds an unspecified IPv4 or IPv6 address; false for another family.
  var isUnspecified: Bool {
    switch Int32(ss_family) {
    case AF_INET: load(as: sockaddr_in.self).isUnspecified
    case AF_INET6: load(as: sockaddr_in6.self).isUnspecified
    default: false
    }
  }

  /// Whether this holds a loopback IPv4 or IPv6 address; false for another family.
  var isLoopback: Bool {
    switch Int32(ss_family) {
    case AF_INET: load(as: sockaddr_in.self).isLoopback
    case AF_INET6: load(as: sockaddr_in6.self).isLoopback
    default: false
    }
  }

  /// Whether this holds a link-local IPv4 or IPv6 address; false for another family.
  var isLinkLocal: Bool {
    switch Int32(ss_family) {
    case AF_INET: load(as: sockaddr_in.self).isLinkLocal
    case AF_INET6: load(as: sockaddr_in6.self).isLinkLocal
    default: false
    }
  }

  /// Whether this holds a multicast IPv4 or IPv6 address; false for another family.
  var isMulticast: Bool {
    switch Int32(ss_family) {
    case AF_INET: load(as: sockaddr_in.self).isMulticast
    case AF_INET6: load(as: sockaddr_in6.self).isMulticast
    default: false
    }
  }

  /// Whether this holds an IPv4-mapped IPv6 address; false for another family.
  var isIPv4Mapped: Bool {
    Int32(ss_family) == AF_INET6 && load(as: sockaddr_in6.self).isIPv4Mapped
  }

  /// The IPv4 address an IPv4-mapped IPv6 address this holds carries; nil for any other.
  var ipv4Mapped: in_addr? {
    Int32(ss_family) == AF_INET6 ? load(as: sockaddr_in6.self).ipv4Mapped : nil
  }

  /// This storage read as `type`; the caller has checked `ss_family`.
  fileprivate func load<T>(as type: T.Type) -> T {
    withUnsafeBytes(of: self) { $0.loadUnaligned(as: type) }
  }
}

public extension AnySocketAddress {
  /// The IP address of `address`, an IPv4 or IPv6 socket address, without its port, IPv6 flow
  /// information or scope: every spelling and port of one address gives an equal value, with
  /// the same hash. An IPv4-mapped IPv6 address is an IPv6 address, so it does not equal its
  /// IPv4 form; compare `ipv4Mapped` for that. Throws `addressFamilyNotSupported` for any
  /// other family.
  init(ipAddressFor address: any SocketAddress) throws {
    // a fresh structure, so that no port, flow information, scope or padding is carried over
    let storage = address.asStorage()
    switch Int32(storage.ss_family) {
    case AF_INET:
      var sin = sockaddr_in()
      sin.sin_family = sa_family_t(AF_INET)
      sin.sin_addr = storage.load(as: sockaddr_in.self).sin_addr
      #if canImport(Darwin)
      sin.sin_len = UInt8(sin.size)
      #endif
      self.init(sin)
    case AF_INET6:
      var sin6 = sockaddr_in6()
      sin6.sin6_family = sa_family_t(AF_INET6)
      sin6.sin6_addr = storage.load(as: sockaddr_in6.self).sin6_addr
      #if canImport(Darwin)
      sin6.sin6_len = UInt8(sin6.size)
      #endif
      self.init(sin6)
    default:
      throw Errno.addressFamilyNotSupported
    }
  }
}
