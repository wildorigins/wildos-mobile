cmake_minimum_required(VERSION 3.24)
project(wild-settings VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Gui Qml Quick DBus Concurrent Sql)

qt_standard_project_setup(REQUIRES 6.5)
if(QT_KNOWN_POLICY_QTP0004)
    qt_policy(SET QTP0004 NEW)
endif()

qt_add_executable(wild-settings
    src/main.cpp
    src/instance.cpp src/instance.h
    src/style.cpp src/style.h
    src/network.cpp src/network.h
    src/sound.cpp src/sound.h
    src/device.cpp src/device.h src/batteryhealth.h
    src/protection.cpp src/protection.h
    src/updates.cpp src/updates.h
    src/apps.cpp src/apps.h
    src/sys.cpp src/sys.h
    src/bluetooth.cpp src/bluetooth.h
    src/secrets.cpp src/secrets.h
    src/fingerprint.cpp src/fingerprint.h
    src/link.cpp src/link.h
    src/mobile.cpp src/mobile.h
)

file(GLOB QML_FILES RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} qml/*.qml qml/*.js)
file(GLOB_RECURSE ASSET_FILES RELATIVE ${CMAKE_CURRENT_SOURCE_DIR} assets/*)
set_source_files_properties(qml/Pebbles.qml qml/Schedule.qml qml/Backup.qml qml/TreeStore.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

# Wild.Ui is an installed QML module (wild-ui); the tooling only needs to
# know it is not ours.
qt_add_qml_module(wild-settings
    URI WildSettings
    VERSION 1.0
    QML_FILES ${QML_FILES}
    RESOURCES ${ASSET_FILES}
    NO_LINT
)

target_link_libraries(wild-settings PRIVATE Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick Qt6::DBus Qt6::Concurrent Qt6::Sql pam)

install(TARGETS wild-settings RUNTIME DESTINATION bin)

option(BUILD_TESTING "Build the tests" OFF)
if(BUILD_TESTING)
    enable_testing()
    add_executable(battery-health tests/battery-health.cpp)
    target_include_directories(battery-health PRIVATE src)
    add_test(NAME battery-health COMMAND battery-health)
endif()
