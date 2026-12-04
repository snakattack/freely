cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "../client/client_channel.cpp"
  "../client/tun_launcher.cpp"
  "../client/client_contract.cpp"
  "../client/proxy_settings.cpp"
  "../client/proxy_journal.cpp"
  "../client/owned_core.cpp"
  "../client/guardian_wire.cpp"
  "../client/proxy_guardian.cpp"
  "../client/protected_bundle.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX" "WIN32_LEAN_AND_MEAN")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib" "wininet.lib" "winhttp.lib" "iphlpapi.lib" "bcrypt.lib" "ws2_32.lib" "advapi32.lib" "crypt32.lib" "shell32.lib" "ole32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

add_executable(freely_proxy_guardian
  "../client/client_guardian_main.cpp"
  "../client/client_contract.cpp"
  "../client/proxy_settings.cpp"
  "../client/proxy_journal.cpp"
  "../client/owned_core.cpp"
  "../client/guardian_wire.cpp"
  "../client/proxy_guardian.cpp"
  "../client/protected_bundle.cpp"
)
apply_standard_settings(freely_proxy_guardian)
target_compile_definitions(freely_proxy_guardian PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_link_libraries(freely_proxy_guardian PRIVATE wininet winhttp iphlpapi bcrypt ws2_32 advapi32 crypt32 shell32 ole32)
add_dependencies(${BINARY_NAME} freely_proxy_guardian)

add_executable(freely_tun_helper
  "../client/client_contract.cpp"
  "../client/tun_contract.cpp"
  "../client/tun_guard.cpp"
  "../client/tun_network.cpp"
  "../client/tun_journal.cpp"
  "../client/tun_core.cpp"
  "../client/tun_adapter.cpp"
  "../client/tun_runtime.cpp"
  "../client/tun_helper.cpp"
)
apply_standard_settings(freely_tun_helper)
target_compile_definitions(freely_tun_helper PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_link_libraries(freely_tun_helper PRIVATE fwpuclnt ole32 crypt32 iphlpapi ws2_32 advapi32 bcrypt shell32 winhttp dnsapi setupapi)
