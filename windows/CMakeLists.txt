# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(nexus_ssh LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "nexus_ssh")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)
# Allow Flutter plugins (e.g. local_auth_windows) using <experimental/coroutine> to build on MSVC 14.52+ (VS 2026)
add_compile_definitions(_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/runner/nexus-ssh.cmd"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Bundle Microsoft's redistributable ConPTY (conpty.dll + OpenConsole.exe, MIT).
# Windows 10's inbox conhost.exe swallows alternate screen (?1049h), SGR mouse
# tracking (?1002h/?1006h), and synchronized output (?2026h), causing TUI apps
# (e.g. Textual, Qwen Code, Claude Code, Gemini CLI) to misrender cursors/frames
# and break mouse input. win_conpty.rs sideloads conpty.dll from the executable
# directory with PSEUDOCONSOLE_PASSTHROUGH_MODE so sibling OpenConsole.exe passes
# VT sequences directly through to xterm3.
set(NEXUS_CONPTY_VERSION "1.25.261109001")
set(NEXUS_CONPTY_SHA256 "3D77F535DF848E44225C2A8912AC844FECB23F3057732B639F3034B587496F09")
set(NEXUS_CONPTY_URL
  "https://api.nuget.org/v3-flatcontainer/microsoft.windows.console.conpty/${NEXUS_CONPTY_VERSION}/microsoft.windows.console.conpty.${NEXUS_CONPTY_VERSION}.nupkg"
)

if(CMAKE_GENERATOR_PLATFORM MATCHES "^[Aa][Rr][Mm]64$" OR CMAKE_SYSTEM_PROCESSOR MATCHES "^[Aa][Rr][Mm]64$")
  set(NEXUS_CONPTY_ARCH "arm64")
elseif(CMAKE_GENERATOR_PLATFORM MATCHES "^([Ww][Ii][Nn]32|[Xx]86)$")
  set(NEXUS_CONPTY_ARCH "x86")
else()
  set(NEXUS_CONPTY_ARCH "x64")
endif()

set(NEXUS_CONPTY_CACHE_DIR "${CMAKE_BINARY_DIR}/conpty/${NEXUS_CONPTY_VERSION}")
set(NEXUS_CONPTY_NUPKG "${NEXUS_CONPTY_CACHE_DIR}/Microsoft.Windows.Console.ConPTY.${NEXUS_CONPTY_VERSION}.nupkg")
set(NEXUS_CONPTY_EXTRACT_DIR "${NEXUS_CONPTY_CACHE_DIR}/extracted")
set(NEXUS_CONPTY_DLL "${NEXUS_CONPTY_EXTRACT_DIR}/runtimes/win-${NEXUS_CONPTY_ARCH}/native/conpty.dll")
set(NEXUS_OPENCONSOLE_EXE "${NEXUS_CONPTY_EXTRACT_DIR}/build/native/runtimes/${NEXUS_CONPTY_ARCH}/OpenConsole.exe")

if(NOT EXISTS "${NEXUS_CONPTY_DLL}" OR NOT EXISTS "${NEXUS_OPENCONSOLE_EXE}")
  file(MAKE_DIRECTORY "${NEXUS_CONPTY_CACHE_DIR}")
  if(EXISTS "${NEXUS_CONPTY_NUPKG}")
    file(SHA256 "${NEXUS_CONPTY_NUPKG}" NEXUS_CONPTY_EXISTING_SHA)
    string(TOUPPER "${NEXUS_CONPTY_EXISTING_SHA}" NEXUS_CONPTY_EXISTING_SHA)
    if(NOT NEXUS_CONPTY_EXISTING_SHA STREQUAL "${NEXUS_CONPTY_SHA256}")
      file(REMOVE "${NEXUS_CONPTY_NUPKG}")
    endif()
  endif()
  if(NOT EXISTS "${NEXUS_CONPTY_NUPKG}")
    message(STATUS "Downloading Microsoft.Windows.Console.ConPTY ${NEXUS_CONPTY_VERSION} (${NEXUS_CONPTY_ARCH})...")
    file(DOWNLOAD
      "${NEXUS_CONPTY_URL}"
      "${NEXUS_CONPTY_NUPKG}"
      EXPECTED_HASH "SHA256=${NEXUS_CONPTY_SHA256}"
      TLS_VERIFY ON
      STATUS NEXUS_CONPTY_DL_STATUS
    )
    list(GET NEXUS_CONPTY_DL_STATUS 0 NEXUS_CONPTY_DL_CODE)
    if(NOT NEXUS_CONPTY_DL_CODE EQUAL 0)
      list(GET NEXUS_CONPTY_DL_STATUS 1 NEXUS_CONPTY_DL_MSG)
      file(REMOVE "${NEXUS_CONPTY_NUPKG}")
      message(FATAL_ERROR
        "Failed to download Microsoft.Windows.Console.ConPTY ${NEXUS_CONPTY_VERSION}: ${NEXUS_CONPTY_DL_MSG}"
      )
    endif()
  endif()
  file(REMOVE_RECURSE "${NEXUS_CONPTY_EXTRACT_DIR}")
  file(MAKE_DIRECTORY "${NEXUS_CONPTY_EXTRACT_DIR}")
  file(ARCHIVE_EXTRACT
    INPUT "${NEXUS_CONPTY_NUPKG}"
    DESTINATION "${NEXUS_CONPTY_EXTRACT_DIR}"
  )
endif()

if(NOT EXISTS "${NEXUS_CONPTY_DLL}" OR NOT EXISTS "${NEXUS_OPENCONSOLE_EXE}")
  message(FATAL_ERROR
    "Expected ConPTY binaries not found after extraction: ${NEXUS_CONPTY_DLL}, ${NEXUS_OPENCONSOLE_EXE}"
  )
endif()

install(FILES "${NEXUS_CONPTY_DLL}" "${NEXUS_OPENCONSOLE_EXE}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
