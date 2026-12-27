#pragma once
#include "native_ui.h"
#include <objidl.h>
#include <wincrypt.h>

namespace clipboard {
inline DWORD ownSequence = 0;
inline UINT pngFormat() {
    static UINT format = RegisterClipboardFormatW(L"PNG");
    return format;
}
struct Lock {
    bool opened;
    explicit Lock(HWND owner) : opened(OpenClipboard(owner) != FALSE) {}
    ~Lock() {
        if (opened)
            CloseClipboard();
    }
};
inline std::string base64(const BYTE *bytes, DWORD length) {
    DWORD size = 0;
    if (!CryptBinaryToStringA(bytes, length, CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF, nullptr, &size))
        return {};
    std::string result(size, 0);
    if (!CryptBinaryToStringA(bytes, length, CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF, result.data(), &size))
        return {};
    result.resize(size);
    while (!result.empty() && result.back() == '\0')
        result.pop_back();
    return result;
}
inline std::vector<BYTE> decode(const std::string &value) {
    if (value.size() > 28'000'000)
        return {};
    DWORD size = 0;
    if (!CryptStringToBinaryA(value.data(), static_cast<DWORD>(value.size()), CRYPT_STRING_BASE64, nullptr,
                              &size, nullptr, nullptr))
        return {};
    std::vector<BYTE> result(size);
    if (!CryptStringToBinaryA(value.data(), static_cast<DWORD>(value.size()), CRYPT_STRING_BASE64,
                              result.data(), &size, nullptr, nullptr))
        return {};
    return result;
}
inline std::unique_ptr<Gdiplus::Bitmap> bitmap(const BYTE *bytes, size_t size, bool forRecognition = false) {
    if (!size || size > (forRecognition ? 128u : 20u) * 1024 * 1024)
        return {};
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (!memory)
        return {};
    void *data = GlobalLock(memory);
    if (!data) {
        GlobalFree(memory);
        return {};
    }
    memcpy(data, bytes, size);
    GlobalUnlock(memory);
    IStream *stream = nullptr;
    if (FAILED(CreateStreamOnHGlobal(memory, TRUE, &stream))) {
        GlobalFree(memory);
        return {};
    }
    std::unique_ptr<Gdiplus::Bitmap> result;
    {
        Gdiplus::Bitmap image(stream);
        auto w = image.GetWidth(), h = image.GetHeight();
        if (image.GetLastStatus() == Gdiplus::Ok && w && h && uint64_t(w) * h <= (forRecognition ? 32'000'000 : 16'000'000))
            result.reset(image.Clone(0, 0, static_cast<INT>(w), static_cast<INT>(h), PixelFormat32bppPARGB));
    }
    stream->Release();
    return result;
}
inline std::unique_ptr<Gdiplus::Bitmap> bitmap(const std::string &value) {
    auto bytes = decode(value);
    return bitmap(bytes.data(), bytes.size());
}
inline constexpr CLSID pngEncoder = {0x557cf406, 0x1a04, 0x11d3, {0x9a, 0x73, 0, 0, 0xf8, 0x1e, 0xf3, 0x2e}};

inline std::string historyPNG(IStream *stream) {
    STATSTG stat{};
    HGLOBAL memory = nullptr;
    if (FAILED(stream->Stat(&stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart > 20 * 1024 * 1024 ||
        FAILED(GetHGlobalFromStream(stream, &memory))) return {};
    const auto *data = static_cast<const BYTE *>(GlobalLock(memory));
    if (!data) return {};
    std::string result;
    try { result = base64(data, stat.cbSize.LowPart); }
    catch (...) { /* Failure to encode a history entry must not block the copy. */ }
    GlobalUnlock(memory);
    return result;
}

// Capture frames are already bounded. The smaller history budget must never
// prevent pasting a valid high-resolution screenshot or panorama.
inline bool writePixels(HWND owner, const BYTE *pixels, int width, int height, std::string *history) {
    if (!pixels || width < 1 || height < 1) return false;
    if (history) history->clear();
    HGLOBAL png = nullptr;
    IStream *stream = nullptr;
    if (!pngFormat() || FAILED(CreateStreamOnHGlobal(nullptr, FALSE, &stream))) return false;
    Gdiplus::Bitmap image(width, height, width * 4, PixelFormat32bppARGB, const_cast<BYTE *>(pixels));
    const bool encoded = image.Save(stream, &pngEncoder, nullptr) == Gdiplus::Ok;
    if (encoded && history && uint64_t(width) * height <= 16'000'000) *history = historyPNG(stream);
    GetHGlobalFromStream(stream, &png);
    stream->Release();
    if (!png || !encoded) {
        if (png) GlobalFree(png);
        return false;
    }

    // Supply a standard bottom-up DIB for apps that don't paste PNG.
    const size_t stride = size_t(width) * 4;
    HGLOBAL dib = GlobalAlloc(GMEM_MOVEABLE, sizeof(BITMAPINFOHEADER) + stride * height);
    auto *info = dib ? static_cast<BITMAPINFOHEADER *>(GlobalLock(dib)) : nullptr;
    if (info) {
        *info = {};
        info->biSize = sizeof(*info);
        info->biWidth = width;
        info->biHeight = height;
        info->biPlanes = 1;
        info->biBitCount = 32;
        info->biCompression = BI_RGB;
        info->biSizeImage = static_cast<DWORD>(stride * height);
        auto *dest = reinterpret_cast<BYTE *>(info + 1);
        for (int y = 0; y < height; ++y)
            memcpy(dest + y * stride, pixels + (height - y - 1) * stride, stride);
        GlobalUnlock(dib);
    }
    bool ok = false;
    {
        Lock lock(owner);
        if (lock.opened && EmptyClipboard()) {
            if (SetClipboardData(pngFormat(), png)) {
                png = nullptr;
                ok = true;
            }
            if (info && SetClipboardData(CF_DIB, dib)) {
                dib = nullptr;
                ok = true;
            }
        }
    }
    if (png) GlobalFree(png);
    if (dib) GlobalFree(dib);
    if (ok) ownSequence = GetClipboardSequenceNumber();
    return ok;
}
inline std::string encode(Gdiplus::Bitmap &image) {
    IStream *stream = nullptr;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream)))
        return {};
    std::string result;
    if (image.Save(stream, &pngEncoder, nullptr) == Gdiplus::Ok)
        result = historyPNG(stream);
    stream->Release();
    return result;
}
struct Content {
    std::string body;
    bool image = false;
    bool busy = false;
};
inline Content read(HWND owner) {
    Lock lock(owner);
    if (!lock.opened)
        return {{}, false, true};
    if (HANDLE handle = GetClipboardData(pngFormat())) {
        SIZE_T size = GlobalSize(handle);
        const BYTE *data = static_cast<const BYTE *>(GlobalLock(handle));
        std::string content;
        if (data) {
            if (bitmap(data, size))
                content = base64(data, static_cast<DWORD>(size));
            GlobalUnlock(handle);
        }
        if (!content.empty())
            return {content, true, false};
    }
    if (HBITMAP handle = static_cast<HBITMAP>(GetClipboardData(CF_BITMAP))) {
        BITMAP info{};
        GetObjectW(handle, sizeof(info), &info);
        if (info.bmWidth > 0 && info.bmHeight > 0 && uint64_t(info.bmWidth) * info.bmHeight <= 16'000'000) {
            Gdiplus::Bitmap image(handle, nullptr);
            auto content = encode(image);
            if (!content.empty())
                return {content, true, false};
        }
    }
    if (HANDLE handle = GetClipboardData(CF_UNICODETEXT)) {
        const auto *data = static_cast<const wchar_t *>(GlobalLock(handle));
        if (data) {
            size_t cap = GlobalSize(handle) / sizeof(wchar_t), n = 0;
            while (n < cap && data[n])
                ++n;
            std::wstring value;
            if (n < cap)
                value.assign(data, n);
            GlobalUnlock(handle);
            if (!value.empty())
                return {ui::utf8(value), false, false};
        }
    }
    return {};
}
inline bool write(HWND owner, const std::string &content, bool image) {
    std::vector<BYTE> bytes;
    std::wstring value;
    HBITMAP native = nullptr;
    if (image) {
        bytes = decode(content);
        auto bmp = bitmap(bytes.data(), bytes.size());
        if (!bmp)
            return false;
        bmp->GetHBITMAP(Gdiplus::Color(255, 255, 255), &native);
    } else
        value = ui::wide(content);
    SIZE_T size = image ? bytes.size() : (value.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (!memory) {
        if (native)
            DeleteObject(native);
        return false;
    }
    void *data = GlobalLock(memory);
    if (!data) {
        GlobalFree(memory);
        if (native)
            DeleteObject(native);
        return false;
    }
    memcpy(data, image ? static_cast<const void *>(bytes.data()) : static_cast<const void *>(value.c_str()),
           size);
    GlobalUnlock(memory);
    bool ok = false;
    {
        Lock lock(owner);
        if (lock.opened && EmptyClipboard()) {
            ok = SetClipboardData(image ? pngFormat() : CF_UNICODETEXT, memory) != nullptr;
            if (ok)
                memory = nullptr;
            if (native && SetClipboardData(CF_BITMAP, native))
                native = nullptr;
        }
    }
    if (memory)
        GlobalFree(memory);
    if (native)
        DeleteObject(native);
    if (ok) ownSequence = GetClipboardSequenceNumber();
    return ok;
}
} // namespace clipboard
