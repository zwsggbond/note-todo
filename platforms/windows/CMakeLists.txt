cmake_minimum_required(VERSION 3.24)
project(ClipboardNotes LANGUAGES CXX)
if(NOT WIN32 OR NOT MSVC OR NOT CMAKE_SIZEOF_VOID_P EQUAL 8)
    message(FATAL_ERROR "Build with Visual Studio 2022 x64 on Windows")
endif()
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
find_program(CARGO_EXECUTABLE cargo REQUIRED)
get_filename_component(REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
find_package(Python3 COMPONENTS Interpreter REQUIRED)
execute_process(COMMAND "${Python3_EXECUTABLE}" "${REPO_ROOT}/scripts/release/dependencies.py" windows
    COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${Python3_EXECUTABLE}" "${REPO_ROOT}/scripts/release/configure.py"
    COMMAND_ERROR_IS_FATAL ANY)
set(WINSPARKLE "${REPO_ROOT}/platforms/vendor/winsparkle/WinSparkle-0.9.4")
set(RUST_TARGET_DIR "${CMAKE_CURRENT_BINARY_DIR}/rust")
set(RUST_LIB "${RUST_TARGET_DIR}/x86_64-pc-windows-msvc/release/clipboard_notes_core.lib")
file(GLOB RUST_SOURCES CONFIGURE_DEPENDS "${REPO_ROOT}/core/src/*.rs")
add_custom_command(OUTPUT "${RUST_LIB}"
    # Match /MT for Rust and the bundled SQLite C build, including the bridge test.
    COMMAND ${CMAKE_COMMAND} -E env "CARGO_TARGET_DIR=${RUST_TARGET_DIR}"
        "CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUSTFLAGS=-Ctarget-feature=+crt-static"
        ${CARGO_EXECUTABLE} build --locked --release --target x86_64-pc-windows-msvc --manifest-path "${REPO_ROOT}/core/Cargo.toml"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/CMakeLists.txt" ${RUST_SOURCES} "${REPO_ROOT}/core/Cargo.toml" "${REPO_ROOT}/core/Cargo.lock"
    VERBATIM)
add_custom_target(rust_core DEPENDS "${RUST_LIB}")
add_executable(ClipboardNotes WIN32 src/main.cpp src/native_ui.h src/theme.h src/clipboard.h src/settings.h app.manifest)
add_custom_target(ocr_runtime
    COMMAND "${Python3_EXECUTABLE}" "${REPO_ROOT}/scripts/release/windows_ocr.py"
        "$<TARGET_FILE_DIR:ClipboardNotes>/ocr"
    VERBATIM)
add_dependencies(ClipboardNotes rust_core ocr_runtime)
target_include_directories(ClipboardNotes PRIVATE "${REPO_ROOT}/include" "${WINSPARKLE}/include")
target_link_libraries(ClipboardNotes PRIVATE "${WINSPARKLE}/x64/Release/WinSparkle.lib")
add_custom_command(TARGET ClipboardNotes POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${WINSPARKLE}/x64/Release/WinSparkle.dll" "$<TARGET_FILE_DIR:ClipboardNotes>"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${WINSPARKLE}/COPYING" "$<TARGET_FILE_DIR:ClipboardNotes>/WinSparkle-LICENSE")
target_compile_definitions(ClipboardNotes PRIVATE UNICODE _UNICODE _WIN32_WINNT=0x0A00 WINVER=0x0A00)
target_compile_options(ClipboardNotes PRIVATE /W4 /utf-8 /EHsc)
target_link_libraries(ClipboardNotes PRIVATE "${RUST_LIB}" synchronization user32 gdi32 shell32 ole32 advapi32 userenv ws2_32 bcrypt ntdll uuid kernel32 dbghelp gdiplus comctl32 dwmapi crypt32 imm32 shcore)
install(TARGETS ClipboardNotes RUNTIME DESTINATION .)
install(FILES "${WINSPARKLE}/x64/Release/WinSparkle.dll" DESTINATION .)
install(DIRECTORY "$<TARGET_FILE_DIR:ClipboardNotes>/ocr" DESTINATION .
    FILES_MATCHING PATTERN "RapidOcrOnnx.dll" PATTERN "ch_*.onnx" PATTERN "ppocr_keys_v1.txt" PATTERN "LICENSES.txt")

include(CTest)
if(BUILD_TESTING)
    foreach(test_name IN ITEMS capture_pin capture_keys)
        add_executable(${test_name}_test tests/${test_name}.cpp)
        target_compile_options(${test_name}_test PRIVATE /W4 /utf-8 /EHsc /UNDEBUG)
        add_test(NAME ${test_name} COMMAND ${test_name}_test)
    endforeach()
    add_executable(offline_ocr_test tests/offline_ocr.cpp)
    add_dependencies(offline_ocr_test ocr_runtime)
    target_compile_definitions(offline_ocr_test PRIVATE UNICODE _UNICODE _WIN32_WINNT=0x0A00 WINVER=0x0A00)
    target_compile_options(offline_ocr_test PRIVATE /W4 /utf-8 /EHsc)
    target_link_libraries(offline_ocr_test PRIVATE gdi32 ole32 crypt32 psapi)
    add_test(NAME offline_ocr COMMAND offline_ocr_test)
    set_tests_properties(offline_ocr PROPERTIES TIMEOUT 90)
    add_executable(update_lifecycle_test tests/update_lifecycle.cpp)
    add_test(NAME update_lifecycle COMMAND update_lifecycle_test)
    add_executable(panel_delay_test tests/panel_delay.cpp)
    add_test(NAME panel_delay COMMAND panel_delay_test)
    add_executable(reveal_geometry_test tests/reveal_geometry.cpp)
    add_test(NAME reveal_geometry COMMAND reveal_geometry_test)
    add_executable(core_bridge_test tests/core_bridge.cpp)
    add_dependencies(core_bridge_test rust_core)
    target_include_directories(core_bridge_test PRIVATE "${REPO_ROOT}/include")
    target_compile_options(core_bridge_test PRIVATE /W4 /utf-8 /EHsc)
    target_link_libraries(core_bridge_test PRIVATE "${RUST_LIB}" synchronization userenv ws2_32 bcrypt ntdll advapi32 kernel32 dbghelp)
    add_test(NAME core_bridge COMMAND core_bridge_test)
    add_test(NAME native_ui COMMAND ClipboardNotes --ui-test "${CMAKE_CURRENT_BINARY_DIR}/ui-snapshots")
    set_tests_properties(native_ui PROPERTIES TIMEOUT 90)
    find_package(Python3 COMPONENTS Interpreter)
    if(Python3_FOUND)
        add_test(NAME macos_parity COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tests/parity.py")
    endif()
endif()
