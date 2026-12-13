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

qt_add_executable(Turin MACOSX_BUNDLE
  app/app-host.hpp
  app/app-host.mm
  app/main.mm
)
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
