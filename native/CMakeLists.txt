cmake_minimum_required(VERSION 3.15)
project(GarnetEffekseer LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
if(MSVC)
    # Crystal links with the dynamic CRT, and src/garnet-effekseer.cr expects
    # build/garnet-effekseer.lib and build/Effekseer.lib whatever
    # configuration the Visual Studio generator builds (it otherwise nests
    # them in <Config>/). The vendored sources are UTF-8.
    set(CMAKE_MSVC_RUNTIME_LIBRARY MultiThreadedDLL)
    foreach(config IN ITEMS "" _DEBUG _RELEASE _RELWITHDEBINFO _MINSIZEREL)
        set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY${config} ${CMAKE_BINARY_DIR})
    endforeach()
    add_compile_options(/utf-8)
endif()
function(filterfolder files)
endfunction()
function(warnerror target)
endfunction()
add_subdirectory(vendor/core)
add_library(garnet-effekseer STATIC bridge.cpp)
target_link_libraries(garnet-effekseer PRIVATE Effekseer)
