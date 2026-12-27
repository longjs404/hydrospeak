cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.

# Copy shared resources into this build, never into Pub's package cache.
set(SUITE_BUILD "${CMAKE_CURRENT_BINARY_DIR}/linkhub")
file(MAKE_DIRECTORY "${SUITE_BUILD}")
execute_process(
  COMMAND powershell.exe -NoProfile -NonInteractive -Command
    "$ErrorActionPreference='Stop'; $cfg=Get-Item -LiteralPath '../.dart_tool/package_config.json'; $pkg=(Get-Content -Raw -Encoding UTF8 -LiteralPath $cfg.FullName | ConvertFrom-Json).packages | Where-Object name -eq 'longjs_linkhub'; $root=([uri]::new([uri]$cfg.FullName,[string]$pkg.rootUri)).LocalPath; Copy-Item -Path (Join-Path $root 'icons/*') -Destination '${SUITE_BUILD}' -Force; Copy-Item -LiteralPath (Join-Path $root 'windows/linkhub_tray.h') -Destination '${SUITE_BUILD}' -Force"
  WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}"
  RESULT_VARIABLE SUITE_COPY)
if(NOT SUITE_COPY EQUAL 0)
  message(FATAL_ERROR "Could not resolve the pinned longjs_linkhub package")
endif()
execute_process(COMMAND powershell.exe -NoProfile -NonInteractive -File "${SUITE_BUILD}/Build.ps1"
  RESULT_VARIABLE SUITE_RENDER)
set(SUITE_ICON "${SUITE_BUILD}/${BINARY_NAME}.ico")
if(NOT SUITE_RENDER EQUAL 0 OR NOT EXISTS "${SUITE_ICON}")
  message(FATAL_ERROR "Could not generate the Windows application icon")
endif()
configure_file(Runner.rc "${SUITE_BUILD}/SuiteRunner.rc" @ONLY)

add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "${SUITE_BUILD}/SuiteRunner.rc"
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
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

target_link_libraries(${BINARY_NAME} PRIVATE comctl32.lib shell32.lib)
target_include_directories(${BINARY_NAME} PRIVATE "${SUITE_BUILD}" "${CMAKE_CURRENT_SOURCE_DIR}")
