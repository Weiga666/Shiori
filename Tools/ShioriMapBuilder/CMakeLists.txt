cmake_minimum_required(VERSION 3.20)
project(ShioriMapBuilder VERSION 1.0.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(SHIORI_CORE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../Packages/ShioriMapCore")

find_package(ZLIB QUIET)
find_package(Threads REQUIRED)

if(APPLE)
    set(SQLITE_LIBS sqlite3)
elseif(DEFINED SHIORI_SQLITE_DIR)
    add_library(builder_sqlite3 STATIC "${SHIORI_SQLITE_DIR}/sqlite3.c")
    target_include_directories(builder_sqlite3 PUBLIC "${SHIORI_SQLITE_DIR}")
    target_compile_definitions(builder_sqlite3 PUBLIC
        SQLITE_ENABLE_FTS5=1
        SQLITE_ENABLE_RTREE=1
        SQLITE_THREADSAFE=1
        SQLITE_DEFAULT_MEMSTATUS=0
    )
    target_compile_options(builder_sqlite3 PRIVATE -O3 -w)
    set(SQLITE_LIBS builder_sqlite3)
else()
    find_package(SQLite3 REQUIRED)
    set(SQLITE_LIBS SQLite::SQLite3)
endif()

add_executable(shiori_map_builder
    src/builder_main.cpp
    src/builder_snet.cpp
    src/builder_sqlite.cpp
    src/builder_pmtiles.cpp
    "${SHIORI_CORE_DIR}/Sources/ShioriMapCore/GeoProjection.cpp"
    "${SHIORI_CORE_DIR}/Sources/ShioriMapCore/MappedFile.cpp"
    "${SHIORI_CORE_DIR}/Sources/ShioriMapCore/PMTilesReader.cpp"
)

target_include_directories(shiori_map_builder PRIVATE
    src
    "${SHIORI_CORE_DIR}/Sources/ShioriMapCore/include"
)

target_link_libraries(shiori_map_builder PRIVATE ${SQLITE_LIBS} Threads::Threads)

if(ZLIB_FOUND)
    target_link_libraries(shiori_map_builder PRIVATE ZLIB::ZLIB)
else()
    get_filename_component(CXX_BIN_DIR "${CMAKE_CXX_COMPILER}" DIRECTORY)
    find_file(MINGW_ZLIB_DLL NAMES zlib1.dll libz.dll PATHS "${CXX_BIN_DIR}" NO_DEFAULT_PATH)
    if(MINGW_ZLIB_DLL)
        target_link_libraries(shiori_map_builder PRIVATE "${MINGW_ZLIB_DLL}")
    else()
        target_link_libraries(shiori_map_builder PRIVATE z)
    endif()
endif()

if(NOT MSVC)
    target_compile_options(shiori_map_builder PRIVATE -O3 -Wall -Wextra)
endif()
