cmake_minimum_required(VERSION 3.24)
project(wild-shell VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Qml Quick DBus Concurrent WaylandClient Sql)
# GSettings in process (src/gsetting.cpp); Qt already runs the GLib loop.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GIO REQUIRED IMPORTED_TARGET gio-2.0)

qt_standard_project_setup(REQUIRES 6.5)

qt_add_executable(wild-shell
    src/main.cpp
    src/apps.cpp src/apps.h
    src/toplevels.cpp src/toplevels.h
    src/notifications.cpp src/notifications.h
    src/sounds.cpp src/sounds.h
    src/screencolour.cpp src/screencolour.h
    src/screenrecorder.cpp src/screenrecorder.h
    src/system.cpp src/system.h src/chargerpolicy.h
    src/auth.cpp src/auth.h
    src/screensaver.cpp src/screensaver.h
    src/shellstate.cpp src/shellstate.h
    src/style.cpp src/style.h
    src/homelayout.cpp src/homelayout.h
    src/media.cpp src/media.h
    src/usage.cpp src/usage.h
    src/focus.cpp src/focus.h
    src/emergencyalerts.cpp src/emergencyalerts.h
    src/clipboardnotice.cpp src/clipboardnotice.h
    src/favourites.cpp src/favourites.h
    src/geoclueagent.cpp src/geoclueagent.h
    src/autobrightness.cpp src/autobrightness.h
    src/proximity.cpp src/proximity.h
    src/hwswitches.cpp src/hwswitches.h
    src/windowcontrol.cpp src/windowcontrol.h
    src/keyboardstate.cpp src/keyboardstate.h
    src/quicksettings.cpp src/quicksettings.h
    src/permissions.cpp src/permissions.h
    src/gsetting.cpp src/gsetting.h
    src/dbusasync.h
    src/idle.cpp src/idle.h
    src/power.cpp src/power.h
    src/calls.cpp src/calls.h
    src/appscope.cpp src/appscope.h
    src/perfstate.cpp src/perfstate.h
    src/haptics.cpp src/haptics.h
    src/fingerprint.cpp src/fingerprint.h
    src/screenshot.cpp src/screenshot.h
    src/keyring.cpp src/keyring.h
    src/linkapprovals.cpp src/linkapprovals.h
    src/inhibit.cpp src/inhibit.h
    src/rotation.cpp src/rotation.h
    src/testhooks.cpp src/testhooks.h
)

set(TOPLEVEL_XML ${CMAKE_CURRENT_SOURCE_DIR}/protocols/wlr-foreign-toplevel-management-unstable-v1.xml)
qt6_generate_wayland_protocol_client_sources(wild-shell FILES
    ${TOPLEVEL_XML}
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/wlr-screencopy-unstable-v1.xml
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/phosh-private.xml
    # A copy of packages/wild-compositor/protocols/wild-surface-control-v1.xml,
    # so the shell builds on its own; keep the two the same.
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/wild-surface-control-v1.xml
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/ext-idle-notify-v1.xml
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/wlr-output-power-management-unstable-v1.xml
    ${CMAKE_CURRENT_SOURCE_DIR}/protocols/wlr-output-management-unstable-v1.xml
)

# With wayland-scanner installed (libwayland-bin) Qt also generates the
# protocol's C interface definitions the bindings link against.

# Phoc's private protocol refers to screencopy frames, but Qt's generated
# binding does not include their declaration; include it for that file.
set(SCREENCOPY_H ${CMAKE_CURRENT_BINARY_DIR}/wayland-wlr-screencopy-unstable-v1-client-protocol.h)
set_source_files_properties(${CMAKE_CURRENT_BINARY_DIR}/qwayland-phosh-private.cpp PROPERTIES
    COMPILE_OPTIONS "-include;${SCREENCOPY_H}"
    OBJECT_DEPENDS ${SCREENCOPY_H})

file(GLOB_RECURSE QML_FILES RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} qml/*.qml qml/*.js)
set_source_files_properties(qml/Theme.qml qml/Motion.qml qml/Glyphs.qml qml/Clock.qml qml/Sun.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
file(GLOB_RECURSE ASSET_FILES RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} assets/*)

qt_add_qml_module(wild-shell
    URI WildShell
    VERSION 1.0
    QML_FILES ${QML_FILES}
    RESOURCES ${ASSET_FILES}
)

target_link_libraries(wild-shell PRIVATE
    Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::DBus Qt6::Concurrent Qt6::Sql
    Qt6::WaylandClient Qt6::WaylandClientPrivate Qt6::GuiPrivate
    PkgConfig::GIO
    pam
)

install(TARGETS wild-shell RUNTIME DESTINATION libexec)

option(BUILD_TESTING "Build the tests" OFF)
if(BUILD_TESTING)
    enable_testing()
    add_executable(charger-policy tests/charger-policy.cpp)
    target_include_directories(charger-policy PRIVATE src)
    add_test(NAME charger-policy COMMAND charger-policy)
endif()
