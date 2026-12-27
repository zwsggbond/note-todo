#pragma once
#include <windows.h>
#include <atomic>
#include <ctime>
#include <filesystem>
#include <string>
#include <winsparkle.h>
#include "update_config.h"
#include "update_lifecycle.h"

namespace updates {
inline constexpr UINT CanInstall = WM_APP + 20, Shutdown = WM_APP + 21, Resume = WM_APP + 22,
                      Lifecycle = WM_APP + 23;
using update_lifecycle::Event;
struct Transport {
    std::atomic<HWND> owner{nullptr};
    update_lifecycle::PendingEvents pending;
    std::wstring installDirectory;
    bool started = false;
};
inline Transport &transport() {
    // WinSparkle 0.9.4 cleanup does not join checker/downloader workers. Late
    // callbacks can outlive C++ static destruction, so retain their transport
    // until OS process teardown instead of destroying its mutex/CV/string.
    static auto *const instance = new Transport;
    return *instance;
}

inline void detach() {
    transport().owner.store(nullptr);
    transport().pending.clear(); // Cancel callback waits before SDK cleanup.
}
inline void attach(HWND window) {
    detach();
    transport().owner.store(window);
}
inline void notify(Event event) {
    auto &pending = transport().pending;
    auto &owner = transport().owner;
    auto generation = pending.epoch();
    HWND target = owner.load();
    if (!target) return; // Detached host explicitly abandons callbacks.
    auto queued = pending.push(event, generation);
    if (!queued || owner.load() != target) return;
    auto ticket = *queued;
    // Persist first: messages are only wakeups. Preserve Found-before-UI even
    // after timeout by waiting for the host's post-application acknowledgement.
    DWORD_PTR result = 0;
    if (!SendMessageTimeoutW(target, Lifecycle, 0, 0,
                             SMTO_ABORTIFHUNG | SMTO_BLOCK, 5000, &result)) {
        if (owner.load() == target) PostMessageW(target, Lifecycle, 0, 0);
    }
    while (pending.wait(ticket, std::chrono::seconds(1)) == update_lifecycle::PendingEvents::Delivery::Pending) {
        if (owner.load() != target) return;
        PostMessageW(target, Lifecycle, 0, 0); // Retry a failed/late wakeup, never the event itself.
    }
}
inline bool begin(Event event) {
    // Called only by the host UI thread. Drain callbacks before testing busy,
    // and return the result of this particular begin, not a queued callback.
    HWND target = transport().owner.load();
    if (!target || (event != Event::ManualBegin && event != Event::AutoBegin)) return false;
    return SendMessageW(target, Lifecycle, static_cast<WPARAM>(event), 1) != 0;
}
inline int __cdecl canShutdown() {
    HWND target = transport().owner.load();
    if (!target) return 0;
    DWORD_PTR result = 0;
    return SendMessageTimeoutW(target, CanInstall, 0, 0, SMTO_ABORTIFHUNG | SMTO_BLOCK,
                               5000, &result) && result ? 1 : 0;
}
inline void __cdecl shutdown() {
    if (HWND target = transport().owner.load()) PostMessageW(target, Shutdown, 0, 0);
}
inline void __cdecl error() { notify(Event::Error); }
inline void __cdecl found() { notify(Event::Found); }
inline void __cdecl notFound() { notify(Event::NotFound); }
inline void __cdecl cancelled() { notify(Event::Cancelled); }
inline void __cdecl dismissed() { notify(Event::Dismissed); }
inline int __cdecl runInstaller(const wchar_t *path) {
    // /D must be the last NSIS argument and must not be quoted (NSIS syntax).
    // The signed installer waits for this process to exit before touching files.
    std::wstring command = L"\"" + std::wstring(path) + L"\" /S /UPDATE /PID=" +
                           std::to_wstring(GetCurrentProcessId()) + L" /D=" + transport().installDirectory;
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION process{};
    if (!CreateProcessW(path, command.data(), nullptr, nullptr, FALSE, 0, nullptr,
                        nullptr, &startup, &process)) {
        error();
        return WINSPARKLE_RETURN_ERROR;
    }
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
    return 1;
}
inline void check() {
    if (transport().started && begin(Event::ManualBegin))
        win_sparkle_check_update_with_ui();
}
inline void tick(bool enabled) {
    if (!transport().started || !enabled) return;
    if (update_lifecycle::automaticDue(std::time(nullptr), win_sparkle_get_last_check_time()) &&
        begin(Event::AutoBegin))
        win_sparkle_check_update_without_ui();
}
inline void automatic(bool enabled) { tick(enabled); }
inline void start(HWND window, const std::filesystem::path &executable, bool automaticEnabled) {
    attach(window);
    transport().installDirectory = executable.parent_path().wstring();
    win_sparkle_set_app_details(L"ClipboardNotes", L"note-todo", UpdateVersion);
    win_sparkle_set_app_build_version(UpdateBuild);
    win_sparkle_set_registry_path("Software\\ClipboardNotes\\Updates");
    win_sparkle_set_appcast_url(UpdateFeed);
    if (!win_sparkle_set_eddsa_public_key(UpdatePublicKey)) return;
    win_sparkle_set_lang("zh_CN");
    win_sparkle_set_can_shutdown_callback(canShutdown);
    win_sparkle_set_shutdown_request_callback(shutdown);
    win_sparkle_set_user_run_installer_callback(runInstaller);
    win_sparkle_set_error_callback(error);
    win_sparkle_set_did_find_update_callback(found);
    win_sparkle_set_did_not_find_update_callback(notFound);
    win_sparkle_set_update_cancelled_callback(cancelled);
    win_sparkle_set_update_dismissed_callback(dismissed);
    // Disable the SDK's independent periodic checker before init. Both manual
    // and scheduled requests must pass the same host-owned single-flight gate.
    win_sparkle_set_automatic_check_for_updates(0);
    win_sparkle_init();
    transport().started = true;
    tick(automaticEnabled);
}
inline void stop() {
    detach();
    if (transport().started) win_sparkle_cleanup();
    transport().started = false;
}
}
