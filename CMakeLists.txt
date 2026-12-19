cmake_minimum_required(VERSION 3.24)
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/VERSION" TURIN_VERSION LIMIT_COUNT 1)
if(CMAKE_HOST_APPLE)
  # Apple silicon on macOS 15 or later. Set before project() so the
  # toolchain is configured for them.
  set(CMAKE_OSX_ARCHITECTURES arm64 CACHE STRING "")
  set(CMAKE_OSX_DEPLOYMENT_TARGET 15.0 CACHE STRING "")
endif()
project(turin VERSION ${TURIN_VERSION} LANGUAGES C CXX)
include(GNUInstallDirs)
include(CTest)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)

# macOS builds the screenshot side alone, as Turin.app (macos/); recording
# and the video editor are Linux's.
if(APPLE)
  enable_language(OBJCXX)
  set(CMAKE_OBJCXX_STANDARD 23)
  set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
  add_compile_options($<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>)
  set(TURIN_PLATFORM macos)
  find_package(Qt6 6.8 REQUIRED COMPONENTS Concurrent Core Gui Widgets Network Test)
  # RecordRequest only: the picker's record mode is Linux's (kPlatformRecord).
  add_library(turin-ipc STATIC src/record-request.cpp src/record-request.h)
  target_include_directories(turin-ipc PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src")
  target_compile_features(turin-ipc PUBLIC cxx_std_23)
  target_link_libraries(turin-ipc PUBLIC Qt6::Core)
  add_subdirectory(snap)
  add_subdirectory(macos)
  return()
endif()

# The desktop layer snap/ links: the directory under snap/src/platform.
set(TURIN_PLATFORM hyprland)

find_package(Qt6 6.8 REQUIRED COMPONENTS
  Concurrent Core DBus Gui Widgets Qml Quick QuickControls2 Multimedia OpenGL Network Test)
# The capture overlay and the recording chrome are layer-shell surfaces.
find_package(LayerShellQt REQUIRED)
# Runs the model that finds the person in camera frames (src/background-blur.*).
find_path(ONNXRUNTIME_INCLUDE_DIR onnxruntime_cxx_api.h PATH_SUFFIXES onnxruntime REQUIRED)

# Contracts between the capture overlay and the video process.
add_library(turin-ipc STATIC
  src/record-request.cpp src/record-request.h
  src/video-ipc.cpp src/video-ipc.h
)
target_include_directories(turin-ipc PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src")
target_compile_features(turin-ipc PUBLIC cxx_std_23)
target_link_libraries(turin-ipc PUBLIC Qt6::Core Qt6::Network)

# Capture overlay, screenshot editor, previews and pins, derived from Omasnap.
add_subdirectory(snap)

# The video editor: recording, edit model, timeline and exports.
add_library(turin-video STATIC
  src/backend.cpp src/backend.h
  src/background-blur.cpp src/background-blur.h
  src/chrome-items.cpp src/chrome-items.h
  src/exporter.cpp src/exporter.h
  src/frames.h
  src/model.cpp src/model.h
  src/recorder.cpp src/recorder.h
  src/recording-chrome.cpp src/recording-chrome.h
  src/recording-layout.cpp src/recording-layout.h
  src/theme.cpp src/theme.h
  src/video-icons.cpp src/video-icons.h
  src/video-owner.cpp src/video-owner.h
  src/video-stage.cpp src/video-stage.h
  src/waveforms.cpp src/waveforms.h
)
target_include_directories(turin-video PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src")
target_compile_features(turin-video PUBLIC cxx_std_23)
target_compile_options(turin-video PRIVATE -Wall -Wextra)
# omasnap-core supplies the recording chrome's theme and fonts.
target_link_libraries(turin-video PUBLIC turin-ipc omasnap-core
  Qt6::Core Qt6::DBus Qt6::Gui Qt6::Widgets Qt6::Qml Qt6::Quick Qt6::QuickControls2
  Qt6::Multimedia Qt6::OpenGL Qt6::Network)
target_include_directories(turin-video SYSTEM PRIVATE "${ONNXRUNTIME_INCLUDE_DIR}")

qt_add_executable(turin
  src/main.cpp
  src/video-app.cpp src/video-app.h
  resources.qrc
)
target_compile_options(turin PRIVATE -Wall -Wextra)
target_link_libraries(turin PRIVATE turin-video omasnap-core)
# The QML import scan only links plugins into static Qt builds, and it would also
# read tests/notification-daemon.qml, a Quickshell file the app never loads.
set_target_properties(turin PROPERTIES QT_QML_MODULE_NO_IMPORT_SCAN TRUE)

if(BUILD_TESTING)
  qt_add_executable(turin-tests tests/integration.cpp resources.qrc)
  target_link_libraries(turin-tests PRIVATE turin-video Qt6::Concurrent Qt6::Test)
  set_target_properties(turin-tests PROPERTIES QT_QML_MODULE_NO_IMPORT_SCAN TRUE)
endif()

install(TARGETS turin RUNTIME DESTINATION "${CMAKE_INSTALL_BINDIR}")
install(FILES packaging/turin.desktop DESTINATION "${CMAKE_INSTALL_DATADIR}/applications")
install(FILES packaging/turin.svg DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps")
install(FILES LICENSE DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/turin")
install(FILES snap/LICENSE DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/turin" RENAME Omasnap-LICENSE)
install(FILES snap/assets/OFL.txt DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/turin" RENAME Neucha-OFL.txt)
install(FILES models/LICENSE DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/turin" RENAME person-model-Apache-2.0.txt)
install(FILES snap/assets/JetBrainsMono-OFL.txt snap/assets/Inter-OFL.txt snap/assets/Lucide-ISC.txt
  DESTINATION "${CMAKE_INSTALL_DATADIR}/licenses/turin")
