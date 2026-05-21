#[[
This source file is part of the SocketAddress open source project

Copyright (c) 2024 PADL Software Pty Ltd and the SocketAddress project authors
Licensed under Apache License v2.0

See https://github.com/PADL/SocketAddress/blob/main/LICENSE.md for license information
#]]

add_library(CLinuxSockAddr INTERFACE)
target_include_directories(CLinuxSockAddr INTERFACE
  $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}>
  $<INSTALL_INTERFACE:${CMAKE_INSTALL_INCLUDEDIR}/CLinuxSockAddr>)

install(FILES
  CLinuxSockAddr.h
  module.modulemap
  DESTINATION ${CMAKE_INSTALL_INCLUDEDIR}/CLinuxSockAddr)

_install_target(CLinuxSockAddr)
set_property(GLOBAL APPEND PROPERTY SOCKET_ADDRESS_EXPORTS CLinuxSockAddr)
