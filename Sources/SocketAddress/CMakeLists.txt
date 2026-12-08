#[[
This source file is part of the SocketAddress open source project

Copyright (c) 2024 PADL Software Pty Ltd and the SocketAddress project authors
Licensed under Apache License v2.0

See https://github.com/PADL/SocketAddress/blob/main/LICENSE.md for license information
#]]

add_library(SocketAddress
  IPAddressClassification.swift
  SocketAddress.swift
  Utils.swift
  WinSDKCompat.swift)
target_link_libraries(SocketAddress
  PUBLIC
    SwiftSystem::SystemPackage
    CLinuxSockAddr)

get_swift_host_os(_swift_os)
set_target_properties(SocketAddress PROPERTIES
  SOVERSION 0
  INTERFACE_INCLUDE_DIRECTORIES
    "$<BUILD_INTERFACE:${CMAKE_Swift_MODULE_DIRECTORY}>;$<INSTALL_INTERFACE:${CMAKE_INSTALL_LIBDIR}/swift/${_swift_os}>")

_install_target(SocketAddress)
set_property(GLOBAL APPEND PROPERTY SOCKET_ADDRESS_EXPORTS SocketAddress)
