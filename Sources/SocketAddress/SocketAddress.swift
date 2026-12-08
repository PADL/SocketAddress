//
// Copyright (c) 2023-2026 PADL Software Pty Ltd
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
#if os(Linux)
import CLinuxSockAddr
#endif
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(WinSDK)
import WinSDK
#endif
import SystemPackage

private func parseIPv4PresentationAddress(_ presentationAddress: String) -> (String, UInt16?) {
  var port: UInt16?
  let addressPort = presentationAddress.split(separator: ":", maxSplits: 2)
  if addressPort.count > 1 {
    port = UInt16(addressPort[1])
  }

  guard let address = addressPort.first else { return (presentationAddress, nil) }
  return (String(address), port)
}

private func parseIPv6PresentationAddress(_ presentationAddress: String) throws
  -> (String, UInt16?)
{
  // Try bracketed format first: [address]:port or [address]
  let bracketedRegex: Regex = #/\[([0-9a-fA-F:]+)\](:(\d+))?/#
  if let match = presentationAddress.firstMatch(of: bracketedRegex) {
    let address = String(match.1)
    let port: UInt16?
    if let portStr = match.3 {
      guard let parsed = UInt16(portStr) else { throw Errno.invalidArgument }
      port = parsed
    } else {
      port = nil
    }
    return (address, port)
  }

  // Assume bare IPv6 address (let inet_pton() validate it)
  return (presentationAddress, nil)
}

/// The (minimum, maximum) length of an address of `family`: the minimum covers the fields the
/// family needs (an unnamed AF_UNIX peer is only `sun_family`), the maximum the whole structure.
private func getSizesForFamily(_ family: sa_family_t) throws -> (Int, Int) {
  switch Int32(family) {
  case AF_INET:
    (
      MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)! + MemoryLayout<in_addr>.size,
      MemoryLayout<sockaddr_in>.size
    )
  case AF_INET6:
    (
      MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)! + MemoryLayout<in6_addr>.size,
      MemoryLayout<sockaddr_in6>.size
    )
  case AF_LOCAL:
    (MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!, MemoryLayout<sockaddr_un>.size)
  #if os(Linux)
  case AF_PACKET:
    // recvfrom() and getsockname() return offsetof(sll_addr) + sll_halen
    (MemoryLayout<sockaddr_ll>.offset(of: \.sll_addr)!, MemoryLayout<sockaddr_ll>.size)
  case AF_NETLINK:
    (MemoryLayout<sockaddr_nl>.size, MemoryLayout<sockaddr_nl>.size)
  #endif
  default:
    throw Errno.addressFamilyNotSupported
  }
}

private func getSizesForFamily(_ family: sa_family_t) throws -> (socklen_t, socklen_t) {
  let sizes: (Int, Int) = try getSizesForFamily(family)
  return (socklen_t(sizes.0), socklen_t(sizes.1))
}

public protocol SocketAddress: Sendable {
  static var family: sa_family_t { get }

  init(family: sa_family_t, presentationAddress: String) throws
  #if compiler(>=6.0)
  mutating func withMutableSockAddr<T, E: Error>(
    _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) throws(E) -> T
  ) throws(E) -> T
  #else
  mutating func withMutableSockAddr<T>(_ body: (UnsafeMutablePointer<sockaddr>, socklen_t) throws
    -> T) rethrows -> T
  #endif
  #if compiler(>=6.0)
  func withSockAddr<R, E: Error>(
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws(E) -> R
  ) throws(E) -> R
  #else
  func withSockAddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) rethrows -> R
  #endif
  var presentationAddress: String { get throws }
  var presentationAddressNoPort: String { get throws }

  var port: UInt16 { get throws }
  var size: socklen_t { get }

  /// The address in a `sockaddr_storage`, the rest of which is zero; what `AnySocketAddress`
  /// compares and hashes.
  func asStorage() -> sockaddr_storage
}

public extension SocketAddress {
  var family: sa_family_t {
    withSockAddr { sa, _ in sa.pointee.sa_family }
  }
}

public extension SocketAddress {
  /// Copies the bytes that `withSockAddr` reports into a `sockaddr_storage`.
  func asStorage() -> sockaddr_storage {
    var ss = sockaddr_storage()
    withSockAddr { sa, size in
      _ = memcpy(&ss, sa, Int(size))
    }
    return ss
  }
}

/// A `sockaddr` value is not a `SocketAddress`: it holds 16 bytes, too few for an AF_INET6,
/// AF_PACKET or most AF_UNIX addresses, so as one it would copy nothing and every such value
/// would be equal. Copy the address with `sockaddr_storage(_:length:)` instead. These members
/// remain, deprecated, for code that called them on a value.
extension sockaddr: @retroactive @unchecked Sendable {
  /// The length of the address this value holds in full, or nil if its family is unknown or
  /// its address may extend past the value (AF_INET6, AF_PACKET, a long AF_UNIX path).
  private var _lengthInValue: Int? {
    guard let sizes: (Int, Int) = try? getSizesForFamily(sa_family) else { return nil }
    let valueSize = MemoryLayout<Self>.size
    #if canImport(Darwin) || os(FreeBSD)
    if sa_len != 0 {
      let length = Int(sa_len)
      return length >= sizes.0 && length <= min(sizes.1, valueSize) ? length : nil
    }
    #endif
    if Int32(sa_family) == AF_LOCAL {
      return _localLengthInValue
    }
    return sizes.1 <= valueSize ? sizes.1 : nil
  }

  /// An AF_UNIX path fits if its NUL lies within the value; an unnamed address is the family
  /// alone. An abstract name never does: it may hold NULs, so its length, which only the
  /// caller knows, cannot be read from the value.
  private var _localLengthInValue: Int? {
    let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
    return withUnsafeBytes(of: self) { bytes in
      let path = bytes[pathOffset...]
      if let first = path.first, first != 0 {
        return path.firstIndex(of: 0).map { $0 + 1 }
      }
      return path.allSatisfy { $0 == 0 } ? pathOffset : nil
    }
  }

  private var _storage: sockaddr_storage {
    get throws {
      guard let length = _lengthInValue else { throw Errno.addressFamilyNotSupported }
      return try withUnsafePointer(to: self) {
        try sockaddr_storage($0, length: socklen_t(length))
      }
    }
  }

  /// The length of the address held in full by this value, or 0 if the address does not fit
  /// in a `sockaddr` value, so no truncated address reaches the kernel or `asStorage()`.
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public var size: socklen_t {
    socklen_t(_lengthInValue ?? 0)
  }

  /// Throws `Errno.addressFamilyNotSupported` if the address does not fit in a `sockaddr`
  /// value, rather than returning a truncated address.
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public func asStorage() throws -> sockaddr_storage {
    try _storage
  }

  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public var presentationAddress: String {
    get throws {
      try _storage.presentationAddress
    }
  }

  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public var presentationAddressNoPort: String {
    get throws {
      try _storage.presentationAddressNoPort
    }
  }

  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public var port: UInt16 {
    get throws {
      try _storage.port
    }
  }

  #if compiler(>=6.0)
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public func withSockAddr<R, E: Error>(
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws(E) -> R
  ) throws(E) -> R {
    let size = socklen_t(_lengthInValue ?? 0)
    return try withUnsafeBytes(of: self) { p throws(E) -> R in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #else
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public func withSockAddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) rethrows
    -> R
  {
    let size = socklen_t(_lengthInValue ?? 0)
    return try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #endif

  #if compiler(>=6.0)
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    let len = socklen_t(_lengthInValue ?? 0)
    return try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), len)
    }
  }
  #else
  @available(*, deprecated, message: "use sockaddr_storage(_:length:)")
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    let len = socklen_t(_lengthInValue ?? 0)
    return try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), len)
    }
  }
  #endif
}

extension sockaddr_in: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_INET)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    guard family == AF_INET else { throw Errno.invalidArgument }
    self = sockaddr_in()
    let (address, port) = parseIPv4PresentationAddress(presentationAddress)
    var sin_port = UInt16()
    var sin_addr = in_addr()
    let result = try Errno.throwingErrno {
      if let port { sin_port = port.bigEndian }
      return inet_pton(AF_INET, address, &sin_addr)
    }
    if result != 1 {
      throw Errno.invalidArgument
    }
    sin_family = family
    self.sin_port = sin_port
    self.sin_addr = sin_addr
    #if canImport(Darwin)
    sin_len = UInt8(size)
    #endif
  }

  public var size: socklen_t {
    socklen_t(MemoryLayout<Self>.size)
  }

  public var presentationAddress: String {
    get throws {
      try "\(presentationAddressNoPort):\(UInt16(bigEndian: sin_port))"
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      var sin = self
      var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      let size = socklen_t(buffer.count)
      return try buffer.withUnsafeMutableBufferPointer { buf in
        guard let base = buf.baseAddress else { throw Errno.lastError }
        guard inet_ntop(AF_INET, &sin.sin_addr, base, numericCast(size)) != nil else {
          throw Errno.lastError
        }
        return String(cString: base)
      }
    }
  }

  public var port: UInt16 {
    get throws {
      UInt16(bigEndian: sin_port)
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeBytes(of: self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif
}

extension sockaddr_in6: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_INET6)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    guard family == AF_INET6 else { throw Errno.invalidArgument }
    self = sockaddr_in6()
    let (address, port) = try parseIPv6PresentationAddress(presentationAddress)
    var sin6_port = UInt16()
    var sin6_addr = in6_addr()
    let result = try Errno.throwingErrno {
      if let port { sin6_port = port.bigEndian }
      return inet_pton(AF_INET6, address, &sin6_addr)
    }
    if result != 1 {
      throw Errno.invalidArgument
    }
    sin6_family = family
    self.sin6_port = sin6_port
    self.sin6_addr = sin6_addr
    #if canImport(Darwin)
    sin6_len = UInt8(size)
    #endif
  }

  public var size: socklen_t {
    socklen_t(MemoryLayout<Self>.size)
  }

  public var presentationAddress: String {
    get throws {
      try "[\(presentationAddressNoPort)]:\(UInt16(bigEndian: sin6_port))"
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      var sin6 = self
      var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      let size = socklen_t(buffer.count)
      return try buffer.withUnsafeMutableBufferPointer { buf in
        guard let base = buf.baseAddress else { throw Errno.lastError }
        guard inet_ntop(AF_INET6, &sin6.sin6_addr, base, numericCast(size)) != nil else {
          throw Errno.lastError
        }
        return String(cString: base)
      }
    }
  }

  public var port: UInt16 {
    get throws {
      UInt16(bigEndian: sin6_port)
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeBytes(of: self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif
}

extension sockaddr_un: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_LOCAL)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    guard family == AF_LOCAL else { throw Errno.invalidArgument }

    self = sockaddr_un()
    var sun = self
    sun.sun_family = family
    var capacity = 0

    try withUnsafeMutablePointer(to: &sun.sun_path) { path in
      let start = path.propertyBasePointer(to: \.0)!
      capacity = MemoryLayout.size(ofValue: path.pointee)
      if capacity <= presentationAddress.utf8.count {
        throw Errno.outOfRange
      }
      start.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
        _ = memcpy(
          UnsafeMutableRawPointer(mutating: dst),
          presentationAddress,
          presentationAddress.utf8.count + 1
        )
      }
    }
    #if os(FreeBSD) || canImport(Darwin)
    sun
      .sun_len = UInt8(
        MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + presentationAddress.utf8
          .count + 1
      )
    #endif
    self = sun
  }

  public var size: socklen_t {
    #if os(FreeBSD) || canImport(Darwin)
    socklen_t(sun_len)
    #else
    socklen_t(MemoryLayout<Self>.size)
    #endif
  }

  /// The family and, for a path name, the path up to its NUL with the rest zero, and on BSD
  /// `sun_len` zero: so a peer's full-length form and one made by
  /// `init(family:presentationAddress:)` compare and hash alike through `AnySocketAddress`.
  /// Unnamed and abstract addresses are copied whole.
  public func asStorage() -> sockaddr_storage {
    var ss = sockaddr_storage()
    withSockAddr { sa, size in
      _ = memcpy(&ss, sa, Int(size))
    }
    let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
    let pathEnd = pathOffset + MemoryLayout.size(ofValue: sun_path)
    withUnsafeMutableBytes(of: &ss) { bytes in
      let path = bytes[pathOffset..<pathEnd]
      guard let first = path.first, first != 0, let nul = path.firstIndex(of: 0) else { return }
      for index in nul..<bytes.count {
        bytes[index] = 0
      }
    }
    #if os(FreeBSD) || canImport(Darwin)
    ss.ss_len = 0
    #endif
    return ss
  }

  public var presentationAddress: String {
    get throws {
      let capacity = MemoryLayout.size(ofValue: sun_path)
      var sun = self
      return withUnsafeMutablePointer(to: &sun.sun_path) { path in
        let start = path.propertyBasePointer(to: \.0)!
        return start
          .withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
            String(cString: dst)
          }
      }
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      try presentationAddress
    }
  }

  public var port: UInt16 {
    get throws {
      throw Errno.addressFamilyNotSupported
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeBytes(of: self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif
}

#if os(Linux)
extension sockaddr_ll: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_PACKET)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    guard family == AF_PACKET else { throw Errno.invalidArgument }

    var sll = sockaddr_ll()
    sll.sll_family = family

    let bytes = try presentationAddress.split(separator: ":").map {
      guard let byte = UInt8($0, radix: 16) else { throw Errno.invalidArgument }
      return byte
    }

    guard bytes.count == ETH_ALEN else { throw Errno.invalidArgument }

    withUnsafeMutablePointer(to: &sll.sll_addr) { addr in
      let start = addr.propertyBasePointer(to: \.0)!
      let capacity = MemoryLayout.size(ofValue: addr.pointee)
      precondition(capacity >= ETH_ALEN)
      _ = start.withMemoryRebound(to: UInt8.self, capacity: capacity) { dst in
        memcpy(UnsafeMutableRawPointer(mutating: dst), bytes, Int(ETH_ALEN))
      }
    }
    sll.sll_halen = UInt8(ETH_ALEN)
    self = sll
  }

  public var size: socklen_t {
    socklen_t(MemoryLayout<Self>.size)
  }

  public var presentationAddress: String {
    get throws {
      var sll = self
      return withUnsafeMutablePointer(to: &sll.sll_addr) { addr in
        let start = addr.propertyBasePointer(to: \.0)!
        let capacity = MemoryLayout.size(ofValue: addr.pointee)
        return start.withMemoryRebound(to: UInt8.self, capacity: capacity) { dst in
          UnsafeBufferPointer(start: dst, count: Int(ETH_ALEN))
            .map { let s = String($0, radix: 16); return $0 < 16 ? "0" + s : s }
            .joined(separator: ":")
        }
      }
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      try presentationAddress
    }
  }

  public var port: UInt16 {
    get throws {
      throw Errno.addressFamilyNotSupported
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeBytes(of: self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif
}

extension sockaddr_nl: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_NETLINK)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    guard let pid = UInt32(presentationAddress) else { throw Errno.invalidArgument }
    try self.init(family: family, pid: pid, groups: 0)
  }

  public init(family: sa_family_t, pid: UInt32, groups: UInt32) throws {
    guard family == AF_NETLINK else { throw Errno.invalidArgument }

    self.init()
    nl_family = family
    nl_pid = pid
    nl_groups = groups
  }

  public var size: socklen_t {
    socklen_t(MemoryLayout<Self>.size)
  }

  public var presentationAddress: String {
    get throws {
      String(describing: nl_pid)
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      try presentationAddress
    }
  }

  public var port: UInt16 {
    get throws {
      throw Errno.addressFamilyNotSupported
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeBytes(of: self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    try withUnsafeBytes(of: self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    try withUnsafeMutableBytes(of: &self) { p in
      try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(p.count))
    }
  }
  #endif
}
#endif

extension sockaddr_storage: SocketAddress, @retroactive @unchecked Sendable {
  public static var family: sa_family_t {
    sa_family_t(AF_UNSPEC)
  }

  public init(family: sa_family_t, presentationAddress: String) throws {
    var ss = Self()
    switch Int32(family) {
    case AF_INET:
      var sin = try sockaddr_in(family: family, presentationAddress: presentationAddress)
      _ = memcpy(&ss, &sin, Int(sin.size))
    case AF_INET6:
      var sin6 = try sockaddr_in6(family: family, presentationAddress: presentationAddress)
      _ = memcpy(&ss, &sin6, Int(sin6.size))
    case AF_LOCAL:
      var sun = try sockaddr_un(family: family, presentationAddress: presentationAddress)
      _ = memcpy(&ss, &sun, Int(sun.size))
    #if os(Linux)
    case AF_PACKET:
      var sll = try sockaddr_ll(family: family, presentationAddress: presentationAddress)
      _ = memcpy(&ss, &sll, Int(sll.size))
    case AF_NETLINK:
      var snl = try sockaddr_nl(family: family, presentationAddress: presentationAddress)
      _ = memcpy(&ss, &snl, Int(snl.size))
    #endif
    default:
      throw Errno.addressFamilyNotSupported
    }
    self = ss
  }

  public var size: socklen_t {
    (try? getSizesForFamily(ss_family))?.1 ?? 0
  }

  public var presentationAddress: String {
    get throws {
      switch Int32(ss_family) {
      case AF_INET:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            try $0.pointee.presentationAddress
          }
        }
      case AF_INET6:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
            try $0.pointee.presentationAddress
          }
        }
      case AF_LOCAL:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_un.self, capacity: 1) {
            try $0.pointee.presentationAddress
          }
        }
      #if os(Linux)
      case AF_PACKET:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_ll.self, capacity: 1) {
            try $0.pointee.presentationAddress
          }
        }
      case AF_NETLINK:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_nl.self, capacity: 1) {
            try $0.pointee.presentationAddress
          }
        }
      #endif
      default:
        throw Errno.addressFamilyNotSupported
      }
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      switch Int32(ss_family) {
      case AF_INET:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            try $0.pointee.presentationAddressNoPort
          }
        }
      case AF_INET6:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
            try $0.pointee.presentationAddressNoPort
          }
        }
      case AF_LOCAL:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_un.self, capacity: 1) {
            try $0.pointee.presentationAddressNoPort
          }
        }
      #if os(Linux)
      case AF_PACKET:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_ll.self, capacity: 1) {
            try $0.pointee.presentationAddressNoPort
          }
        }
      case AF_NETLINK:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_nl.self, capacity: 1) {
            try $0.pointee.presentationAddressNoPort
          }
        }
      #endif
      default:
        throw Errno.addressFamilyNotSupported
      }
    }
  }

  public var port: UInt16 {
    get throws {
      switch Int32(ss_family) {
      case AF_INET:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            try $0.pointee.port
          }
        }
      case AF_INET6:
        return try withUnsafePointer(to: self) { ptr in
          try ptr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
            try $0.pointee.port
          }
        }
      default:
        throw Errno.addressFamilyNotSupported
      }
    }
  }

  #if compiler(>=6.0)
  public func withSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    let family = ss_family
    var storage = self
    return try withUnsafeBytes(of: &storage) { p throws(E) -> T in
      let size: socklen_t = (try? getSizesForFamily(family))?.1 ?? 0
      return try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #else
  public func withSockAddr<T>(_ body: (_ sa: UnsafePointer<sockaddr>, _ size: socklen_t) throws
    -> T) rethrows -> T
  {
    let family = ss_family
    var storage = self
    return try withUnsafeBytes(of: &storage) { p in
      let size: socklen_t = (try? getSizesForFamily(family))?.1 ?? 0
      return try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #endif

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws(E) -> T
  ) throws(E) -> T {
    let family = ss_family
    return try withUnsafeMutableBytes(of: &self) { p throws(E) -> T in
      let size: socklen_t = (try? getSizesForFamily(family))?.1 ?? 0
      return try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #else
  public mutating func withMutableSockAddr<T>(
    _ body: (_ sa: UnsafeMutablePointer<sockaddr>, _ size: socklen_t) throws -> T
  ) rethrows -> T {
    let family = ss_family
    return try withUnsafeMutableBytes(of: &self) { p in
      let size: socklen_t = (try? getSizesForFamily(family))?.1 ?? 0
      return try body(p.baseAddress!.assumingMemoryBound(to: sockaddr.self), size)
    }
  }
  #endif
}

public extension sockaddr_storage {
  /// Copies the address at `pointer`: reads `sa_family`, then `length` bytes, which must lie
  /// within the family's bounds. Without `length`, it copies `sa_len` bytes on BSD and the
  /// family's full structure elsewhere, so the pointer must address that many bytes. Throws
  /// `Errno.addressFamilyNotSupported` for an unknown family, `Errno.outOfRange` for a bad length.
  /// A walk of getifaddrs() must pass `length: nil`: BSD trims a netmask's `sa_len`, below 8 for
  /// a /24, which as a `length` is out of range.
  init(_ pointer: UnsafePointer<sockaddr>, length: socklen_t? = nil) throws {
    let raw = UnsafeRawPointer(pointer)
    let familyOffset = MemoryLayout<sockaddr>.offset(of: \.sa_family)!
    let familyEnd = familyOffset + MemoryLayout<sa_family_t>.size
    if let length, Int(length) < familyEnd {
      throw Errno.outOfRange
    }
    let family = raw.loadUnaligned(fromByteOffset: familyOffset, as: sa_family_t.self)
    let (minimumSize, maximumSize): (Int, Int) = try getSizesForFamily(family)
    let size: Int
    if let length {
      size = Int(length)
      guard size >= minimumSize, size <= maximumSize else { throw Errno.outOfRange }
    } else {
      size = Self.implicitLength(raw, minimumSize: familyEnd, maximumSize: maximumSize)
    }
    var ss = Self()
    withUnsafeMutableBytes(of: &ss) {
      $0.copyMemory(from: UnsafeRawBufferPointer(start: raw, count: size))
    }
    self = ss
  }

  /// Copies an address from its encoding, with the same length rules as `init(_:length:)`.
  init(bytes: [UInt8]) throws {
    self = try bytes.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { throw Errno.outOfRange }
      let length = socklen_t(clamping: buffer.count)
      return try Self(base.assumingMemoryBound(to: sockaddr.self), length: length)
    }
  }

  private static func implicitLength(
    _ raw: UnsafeRawPointer,
    minimumSize: Int,
    maximumSize: Int
  ) -> Int {
    #if canImport(Darwin) || os(FreeBSD)
    // getifaddrs() allocates a netmask or broadcast address only to its sa_len, which BSD trims
    let lengthOffset = MemoryLayout<sockaddr>.offset(of: \.sa_len)!
    let length = Int(raw.load(fromByteOffset: lengthOffset, as: UInt8.self))
    if length != 0 {
      return max(minimumSize, min(length, maximumSize))
    }
    #endif
    return maximumSize
  }
}

public struct AnySocketAddress: Sendable {
  private var _sa: any SocketAddress

  public init(_ sa: any SocketAddress) {
    _sa = sa
  }

  public init(bytes: [UInt8]) throws {
    _sa = try sockaddr_storage(bytes: bytes)
  }
}

extension AnySocketAddress: SocketAddress {
  public static var family: sa_family_t { sa_family_t(AF_UNSPEC) }

  public init(family: sa_family_t, presentationAddress: String) throws {
    switch Int32(family) {
    case AF_INET:
      _sa = try sockaddr_in(family: family, presentationAddress: presentationAddress)
    case AF_INET6:
      _sa = try sockaddr_in6(family: family, presentationAddress: presentationAddress)
    case AF_LOCAL:
      _sa = try sockaddr_un(family: family, presentationAddress: presentationAddress)
    #if os(Linux)
    case AF_PACKET:
      _sa = try sockaddr_ll(family: family, presentationAddress: presentationAddress)
    case AF_NETLINK:
      _sa = try sockaddr_nl(family: family, presentationAddress: presentationAddress)
    #endif
    default:
      throw Errno.addressFamilyNotSupported
    }
  }

  #if compiler(>=6.0)
  public mutating func withMutableSockAddr<T, E: Error>(
    _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) throws(E) -> T
  ) throws(E) -> T { try _sa.withMutableSockAddr(body) }
  #else
  public mutating func withMutableSockAddr<T>(_ body: (
    UnsafeMutablePointer<sockaddr>,
    socklen_t
  ) throws
    -> T) rethrows -> T { try _sa.withMutableSockAddr(body) }
  #endif
  #if compiler(>=6.0)
  public func withSockAddr<R, E: Error>(
    _ body: (UnsafePointer<sockaddr>, socklen_t) throws(E) -> R
  ) throws(E) -> R { try _sa.withSockAddr(body) }
  #else
  public func withSockAddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) throws -> R) rethrows
    -> R { try _sa.withSockAddr(body) }
  #endif

  public var presentationAddress: String {
    get throws {
      try _sa.presentationAddress
    }
  }

  public var presentationAddressNoPort: String {
    get throws {
      try _sa.presentationAddressNoPort
    }
  }

  public var port: UInt16 {
    get throws {
      try _sa.port
    }
  }

  public var size: socklen_t {
    _sa.size
  }

  public func asStorage() -> sockaddr_storage {
    _sa.asStorage()
  }
}

extension AnySocketAddress: Equatable {
  public static func == (lhs: AnySocketAddress, rhs: AnySocketAddress) -> Bool {
    var lhs = lhs.asStorage()
    var rhs = rhs.asStorage()
    return lhs.size == rhs.size &&
      memcmp(&lhs, &rhs, Int(lhs.size)) == 0
  }
}

extension AnySocketAddress: Hashable {
  public func hash(into hasher: inout Hasher) {
    withUnsafeBytes(of: asStorage()) {
      hasher.combine(bytes: $0)
    }
  }
}
