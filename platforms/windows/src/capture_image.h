#pragma once
#include "clipboard.h"
#include "clipboard_notes.h"
#include <shobjidl.h>

namespace screen {
inline int width(RECT r) { return r.right - r.left; }
inline int height(RECT r) { return r.bottom - r.top; }
inline uint64_t count(int w, int h) { return w <= 0 || h <= 0 ? 0 : uint64_t(w) * h; }
inline RECT centered(RECT area, int w, int h) {
    const LONG x = area.left + (width(area) - w) / 2, y = area.top + (height(area) - h) / 2;
    return {x, y, x + w, y + h};
}
inline RECT fit(RECT area, int w, int h) {
    double scale = std::min(double(width(area)) / w, double(height(area)) / h);
    return centered(area, std::max(1, int(w * scale)), std::max(1, int(h * scale)));
}
inline RECT region(POINT from, POINT to, RECT bounds) {
    RECT r{std::min(from.x, to.x), std::min(from.y, to.y), std::max(from.x, to.x), std::max(from.y, to.y)};
    RECT clipped{};
    IntersectRect(&clipped, &r, &bounds);
    return clipped;
}

struct Frame;
using Image = std::shared_ptr<Frame>;

// DIBs and the Rust panorama have the same physical, top-down BGRA8 layout.
// Only the capture window can mutate a panorama. Review, pins and OCR share
// the finished image. No view of Rust storage survives an append or undo.
struct Frame {
    int w = 0, h = 0;
    HBITMAP bitmap = nullptr;
    BYTE *bits = nullptr;
    void *stitch = nullptr;

    Frame() = default;
    Frame(const Frame &) = delete;
    Frame &operator=(const Frame &) = delete;
    ~Frame() {
        if (bitmap) DeleteObject(bitmap);
        if (stitch) cbn_stitch_free(stitch);
    }
    size_t size() const { return size_t(w) * h * 4; }
    const BYTE *pixels() const {
        if (!stitch) return bits;
        uint32_t rows = 0;
        return cbn_stitch_pixels(stitch, &rows);
    }
    BITMAPINFO info() const {
        BITMAPINFO layout{};
        auto &b = layout.bmiHeader;
        b.biSize = sizeof(b);
        b.biWidth = w;
        b.biHeight = -h;
        b.biPlanes = 1;
        b.biBitCount = 32;
        b.biCompression = BI_RGB;
        return layout;
    }
    static Image allocate(int w, int h) {
        if (!count(w, h) || count(w, h) > 32'000'000)
            throw std::runtime_error(u8"图片无效或超过 3200 万像素，请缩小图片。");
        auto frame = std::make_shared<Frame>();
        frame->w = w;
        frame->h = h;
        auto layout = frame->info();
        void *data = nullptr;
        frame->bitmap = CreateDIBSection(nullptr, &layout, DIB_RGB_COLORS, &data, nullptr, 0);
        if (!frame->bitmap || !data) throw std::runtime_error(u8"无法分配图像内存，请尝试较小的选区。");
        frame->bits = static_cast<BYTE *>(data);
        return frame;
    }
    static Image grab(RECT physical) {
        auto frame = allocate(width(physical), height(physical));
        HDC desktop = GetDC(nullptr);
        HDC mem = desktop ? CreateCompatibleDC(desktop) : nullptr;
        auto old = mem ? SelectObject(mem, frame->bitmap) : nullptr;
        const bool ok = old && BitBlt(mem, 0, 0, frame->w, frame->h, desktop, physical.left, physical.top,
                                      SRCCOPY | CAPTUREBLT);
        GdiFlush();
        if (old) SelectObject(mem, old);
        if (mem) DeleteDC(mem);
        if (desktop) ReleaseDC(nullptr, desktop);
        if (!ok) throw std::runtime_error(u8"无法读取屏幕，请重新截图。");
        // BI_RGB does not define the fourth byte. Make every pixel opaque.
        for (size_t i = 3; i < frame->size(); i += 4) frame->bits[i] = 255;
        return frame;
    }
    static Image decode(Gdiplus::Bitmap &source) {
        const UINT w = source.GetWidth(), h = source.GetHeight();
        if (source.GetLastStatus() != Gdiplus::Ok || !w || !h || uint64_t(w) * h > 32'000'000)
            throw std::runtime_error(u8"图片无法解码或超过 3200 万像素。");
        auto frame = allocate(w, h);
        Gdiplus::Bitmap dest(w, h, w * 4, PixelFormat32bppARGB, frame->bits);
        Gdiplus::Graphics g(&dest);
        if (g.Clear(Gdiplus::Color::White) != Gdiplus::Ok ||
            g.DrawImage(&source, 0, 0, frame->w, frame->h) != Gdiplus::Ok)
            throw std::runtime_error(u8"图片解码失败。");
        return frame;
    }
    Image crop(RECT local) const {
        if (local.left < 0 || local.top < 0 || local.right > w || local.bottom > h || IsRectEmpty(&local))
            throw std::runtime_error(u8"选区超出屏幕。");
        auto result = allocate(width(local), height(local));
        const auto *src = pixels() + (size_t(local.top) * w + local.left) * 4;
        for (int y = 0; y < result->h; ++y)
            memcpy(result->bits + size_t(y) * result->w * 4, src + size_t(y) * w * 4, result->w * 4);
        return result;
    }
    Image panorama() const {
        if (count(w, h) > 16'000'000)
            throw std::runtime_error(u8"滚动截图的初始区域最多 1600 万像素，请缩小选区。");
        auto frame = std::make_shared<Frame>();
        frame->stitch = cbn_stitch_new(pixels(), size(), w, h);
        if (!frame->stitch) throw std::runtime_error(u8"无法开始拼接，请重新框选滚动内容。");
        frame->w = w;
        frame->h = h;
        return frame;
    }
    void refreshHeight() {
        uint32_t rows = 0;
        if (!cbn_stitch_pixels(stitch, &rows) || !rows || uint64_t(rows) * w > 32'000'000)
            throw std::runtime_error(u8"拼接结果无效。");
        h = static_cast<int>(rows);
    }
    int push(const Frame &next) {
        if (!stitch || w != next.w) return -1;
        const auto appended = cbn_stitch_push(stitch, next.pixels(), next.size());
        refreshHeight();
        return appended;
    }
    bool undo() {
        if (!stitch || cbn_stitch_undo(stitch) != 1) return false;
        refreshHeight();
        return true;
    }
    void draw(HDC dc, RECT dest, bool fast = false) const {
        if (bitmap && width(dest) == w && height(dest) == h) {
            // The common 1:1 case copies only the destination DC's dirty
            // region, with no interpolation or conversion of the whole DIB.
            HDC src = CreateCompatibleDC(dc);
            auto old = src ? SelectObject(src, bitmap) : nullptr;
            const bool copied = old && BitBlt(dc, dest.left, dest.top, w, h, src, 0, 0, SRCCOPY);
            if (old) SelectObject(src, old);
            if (src) DeleteDC(src);
            if (copied) return;
        }
        auto layout = info();
        int mode = SetStretchBltMode(dc, !fast && (width(dest) < w || height(dest) < h) ? HALFTONE : COLORONCOLOR);
        SetBrushOrgEx(dc, 0, 0, nullptr);
        StretchDIBits(dc, dest.left, dest.top, width(dest), height(dest), 0, 0, w, h, pixels(),
                      &layout, DIB_RGB_COLORS, SRCCOPY);
        SetStretchBltMode(dc, mode);
    }
    bool save(const std::wstring &path) const {
        Gdiplus::Bitmap png(w, h, w * 4, PixelFormat32bppARGB, const_cast<BYTE *>(pixels()));
        return png.Save(path.c_str(), &clipboard::pngEncoder, nullptr) == Gdiplus::Ok;
    }

};

inline std::wstring imagePath(HWND owner, bool save) {
    IFileDialog *picker = nullptr;
    HRESULT hr = CoCreateInstance(save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&picker));
    if (FAILED(hr)) throw std::runtime_error(u8"无法打开图片选择器。");
    const COMDLG_FILTERSPEC filter{save ? L"PNG 图片" : L"图片 (PNG、JPEG、BMP)",
                                  save ? L"*.png" : L"*.png;*.jpg;*.jpeg;*.bmp"};
    FILEOPENDIALOGOPTIONS flags = 0;
    picker->GetOptions(&flags);
    picker->SetOptions(flags | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_DONTADDTORECENT |
                       (save ? FOS_OVERWRITEPROMPT | FOS_STRICTFILETYPES : FOS_FILEMUSTEXIST));
    picker->SetFileTypes(1, &filter);
    if (save) {
        picker->SetDefaultExtension(L"png");
        picker->SetFileName(L"截图.png");
    }
    picker->SetTitle(save ? L"保存截图" : L"选择图片提取文字");
    hr = picker->Show(owner);
    IShellItem *item = nullptr;
    PWSTR path = nullptr;
    if (SUCCEEDED(hr)) hr = picker->GetResult(&item);
    if (SUCCEEDED(hr)) hr = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
    if (item) item->Release();
    picker->Release();
    if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return {};
    if (FAILED(hr) || !path) throw std::runtime_error(u8"无法读取文件路径。");
    std::wstring result(path);
    CoTaskMemFree(path);
    return result;
}
} // namespace screen
