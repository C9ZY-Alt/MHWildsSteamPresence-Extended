cmake_minimum_required(VERSION 3.20)
project(MHWildsSteamPresence LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(BUILD_STEAM_IPC_TEST "Build standalone read-only Steam IPC verification tool" ON)

add_library(MHWildsSteamPresence SHARED
    src/steam_presence.hpp
    src/steam_presence.cpp
    src/plugin_main.cpp
)

target_include_directories(MHWildsSteamPresence PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${CMAKE_CURRENT_SOURCE_DIR}/src
)

target_compile_definitions(MHWildsSteamPresence PRIVATE
    WIN32_LEAN_AND_MEAN
    NOMINMAX
    UNICODE
    _UNICODE
)

if (MSVC)
    target_compile_options(MHWildsSteamPresence PRIVATE /W4 /utf-8 /EHsc)
    target_link_options(MHWildsSteamPresence PRIVATE /DEBUG:NONE)
    set_property(TARGET MHWildsSteamPresence PROPERTY
        MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
endif()

target_link_libraries(MHWildsSteamPresence PRIVATE advapi32)

set_target_properties(MHWildsSteamPresence PROPERTIES
    PREFIX ""
    OUTPUT_NAME "MHWildsSteamPresence"
)

if (BUILD_STEAM_IPC_TEST)
    add_executable(test_steam_ipc
        src/steam_presence.hpp
        src/steam_presence.cpp
        src/test_steam_ipc.cpp
    )
    target_include_directories(test_steam_ipc PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/src
    )
    target_compile_definitions(test_steam_ipc PRIVATE
        WIN32_LEAN_AND_MEAN
        NOMINMAX
        UNICODE
        _UNICODE
    )
    if (MSVC)
        target_compile_options(test_steam_ipc PRIVATE /W4 /utf-8 /EHsc)
        set_property(TARGET test_steam_ipc PROPERTY
            MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
    endif()
    target_link_libraries(test_steam_ipc PRIVATE advapi32)
endif()
