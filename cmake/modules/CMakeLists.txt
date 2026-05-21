#[[
This source file is part of the SocketAddress open source project

Copyright (c) 2024 PADL Software Pty Ltd and the SocketAddress project authors
Licensed under Apache License v2.0

See https://github.com/PADL/SocketAddress/blob/main/LICENSE.md for license information
#]]

include(CMakePackageConfigHelpers)

set(SOCKET_ADDRESS_EXPORTS_FILE
  ${CMAKE_CURRENT_BINARY_DIR}/SocketAddressExports.cmake)

configure_file(SocketAddressConfig.cmake.in
  ${CMAKE_CURRENT_BINARY_DIR}/SocketAddressConfig.cmake)

get_property(SOCKET_ADDRESS_EXPORTS GLOBAL PROPERTY SOCKET_ADDRESS_EXPORTS)
export(TARGETS ${SOCKET_ADDRESS_EXPORTS}
  NAMESPACE SocketAddress::
  FILE ${SOCKET_ADDRESS_EXPORTS_FILE}
  EXPORT_LINK_INTERFACE_LIBRARIES)

install(EXPORT SocketAddressTargets
  FILE SocketAddressTargets.cmake
  NAMESPACE SocketAddress::
  DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/SocketAddress)

configure_package_config_file(
  SocketAddressConfig.cmake.in
  ${CMAKE_CURRENT_BINARY_DIR}/install/SocketAddressConfig.cmake
  INSTALL_DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/SocketAddress)

install(FILES
  ${CMAKE_CURRENT_BINARY_DIR}/install/SocketAddressConfig.cmake
  FindSwiftSystem.cmake
  DESTINATION ${CMAKE_INSTALL_LIBDIR}/cmake/SocketAddress)
