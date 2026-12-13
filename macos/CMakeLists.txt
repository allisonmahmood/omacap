# Turin.app: a menu bar app (LSUIElement) around snap/'s screenshot side.

# The app's AppKit UI. turin-mac-tests links it too: toast.mm sends the
# notifications shared code asks for.
add_library(turin-mac-ui STATIC
  ui/menu-bar.hpp
  ui/menu-bar.mm
  ui/onboarding.hpp
  ui/onboarding.mm
  ui/theme-bridge.hpp
  ui/theme-bridge.mm
  ui/toast.hpp
  ui/toast.mm
)
target_include_directories(turin-mac-ui PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/ui")
target_compile_options(turin-mac-ui PRIVATE -Wall -Wextra -Wpedantic)
target_link_libraries(turin-mac-ui PUBLIC omasnap-core Qt6::Widgets "-framework AppKit")

# Finder and the permission window share the Linux desktop icon.
set(icon_svg "${PROJECT_SOURCE_DIR}/packaging/turin.svg")
set(icon_script "${PROJECT_SOURCE_DIR}/scripts/macos/app-icon.sh")
set(icon "${CMAKE_CURRENT_BINARY_DIR}/Turin.icns")
set(mark "${CMAKE_CURRENT_BINARY_DIR}/Turin.iconset/icon_128x128.png")
add_custom_command(
  OUTPUT "${icon}" "${mark}"
  COMMAND /bin/bash "${icon_script}" "${icon_svg}" "${CMAKE_CURRENT_BINARY_DIR}"
  DEPENDS "${icon_svg}" "${icon_script}"
  VERBATIM
)
set_source_files_properties("${icon}" PROPERTIES MACOSX_PACKAGE_LOCATION Resources)

qt_add_executable(Turin MACOSX_BUNDLE
  "${icon}"
  app/app-host.hpp
  app/app-host.mm
  app/main.mm
)
qt_add_resources(Turin onboarding PREFIX "/" BASE "${CMAKE_CURRENT_BINARY_DIR}" FILES "${mark}")
set_target_properties(Turin PROPERTIES
  MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
  # Where macdeployqt puts Qt's frameworks.
  INSTALL_RPATH "@executable_path/../Frameworks"
)
target_compile_options(Turin PRIVATE -Wall -Wextra -Wpedantic)
target_link_libraries(Turin PRIVATE
  turin-mac-ui
  omasnap-core
  Qt6::Core
  Qt6::Gui
  Qt6::Widgets
  Qt6::Network
  "-framework AppKit"
)
