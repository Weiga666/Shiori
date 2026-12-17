cmake_minimum_required(VERSION 3.20)
project(ShioriMapCore VERSION 1.0.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(ZLIB QUIET)

add_library(shiorimapcore STATIC
    Sources/ShioriMapCore/GeoProjection.cpp
    Sources/ShioriMapCore/MappedFile.cpp
    Sources/ShioriMapCore/PMTilesReader.cpp
    Sources/ShioriMapCore/SpackAssetReader.cpp
    Sources/ShioriMapCore/SnetRoadGraph.cpp
    Sources/ShioriMapCore/ShioriRouter.cpp
    Sources/ShioriMapCore/SqliteSearchEngine.cpp
    Sources/ShioriMapCore/SqliteAlertEngine.cpp
    Sources/ShioriMapCore/LiveTileEncoder.cpp
    Sources/ShioriMapCore/ShioriMapCore.cpp
)

target_include_directories(shiorimapcore PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/Sources/ShioriMapCore/include
)

if(ZLIB_FOUND)
    target_link_libraries(shiorimapcore PUBLIC ZLIB::ZLIB)
else()
    get_filename_component(CXX_BIN_DIR "${CMAKE_CXX_COMPILER}" DIRECTORY)
    find_file(MINGW_ZLIB_DLL NAMES zlib1.dll libz.dll PATHS "${CXX_BIN_DIR}" NO_DEFAULT_PATH)
    if(MINGW_ZLIB_DLL)
        target_link_libraries(shiorimapcore PUBLIC "${MINGW_ZLIB_DLL}")
    else()
        target_link_libraries(shiorimapcore PUBLIC z)
    endif()
endif()

if(APPLE)
    target_link_libraries(shiorimapcore PUBLIC sqlite3)
elseif(DEFINED SHIORI_SQLITE_DIR)
    add_library(shiori_sqlite3 STATIC "${SHIORI_SQLITE_DIR}/sqlite3.c")
    target_include_directories(shiori_sqlite3 PUBLIC "${SHIORI_SQLITE_DIR}")
    target_compile_definitions(shiori_sqlite3 PUBLIC SQLITE_ENABLE_FTS5=1 SQLITE_ENABLE_RTREE=1 SQLITE_THREADSAFE=1)
    target_compile_options(shiori_sqlite3 PRIVATE -O3 -w)
    target_link_libraries(shiorimapcore PUBLIC shiori_sqlite3)
else()
    find_package(SQLite3 REQUIRED)
    target_link_libraries(shiorimapcore PUBLIC SQLite::SQLite3)
endif()

if(MSVC)
    target_compile_options(shiorimapcore PRIVATE /W4 /utf-8)
else()
    target_compile_options(shiorimapcore PRIVATE -O3 -Wall -Wextra)
endif()

if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/Tests/test_shiorimapcore.cpp")
    add_executable(test_shiorimapcore Tests/test_shiorimapcore.cpp)
    target_link_libraries(test_shiorimapcore PRIVATE shiorimapcore)
endif()
