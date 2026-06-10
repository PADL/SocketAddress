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

#if canImport(WinSDK)
import WinSDK

// Winsock does not declare the POSIX `sa_family_t`; the `sa_family` field of
// `sockaddr` (and friends) is typed `ADDRESS_FAMILY`, an unsigned short.
public typealias sa_family_t = ADDRESS_FAMILY

// Winsock spells the local/Unix-domain family `AF_UNIX`; there is no `AF_LOCAL`.
let AF_LOCAL = AF_UNIX

// The ucrt `errno` macro (`(*_errno())`) is not importable into Swift, and in
// any case the socket routines used here (inet_pton/inet_ntop) report failures
// via the Winsock error code rather than the C runtime's errno. Surface that
// instead so `Errno.lastError` is meaningful on Windows.
var errno: Int32 { WSAGetLastError() }
#endif
