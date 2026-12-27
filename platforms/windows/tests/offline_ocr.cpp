#include "../src/offline_ocr.h"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <climits>
#ifdef _WIN32
#include <iostream>
#include <psapi.h>
#endif

using namespace offline_ocr::detail;

static void testLocations() {
    constexpr int stride = 360, height = 180;
    std::vector<uint8_t> pixels(stride * height * 4, 245);
    auto paint = [&](int x, int y, int w, int h) {
        for (int i = y; i < y + h; ++i)
            for (int j = x; j < x + w; ++j)
                std::memset(pixels.data() + (i * stride + j) * 4, 15, 3);
    };
    for (int x : {36, 48, 170, 182}) {
        paint(x, 42, 8, 16);
        paint(x, 82, 8, 16);
    }
    paint(260, 33, 2, 100); // a vertical table border
    auto lines = locate(pixels.data(), stride, {20, 30, 300, 110}, L"甲\n乙\n丙\n丁");
    assert(lines.size() == 4 && lines[0].box.x == 36 && lines[0].box.y == 42);
    assert(lines[1].box.x == 170 && lines[1].box.y == 42 && lines[1].box.w == 21);
    assert(lines[2].box.x == 36 && lines[2].box.y == 82 && lines[2].box.h == 16);
    assert(lines[3].text == L"丁" && lines[3].box.x == 170);
    for (auto &v : pixels) v = 255 - v;
    auto dark = locate(pixels.data(), stride, {20, 30, 300, 110}, L"甲 乙\n丙 丁");
    assert(dark.size() == 2 && dark[0].box.x == 36 && dark[1].box.y == 82);
    std::vector<Located> cropped;
    auto result = tiles(pixels.data() + (30 * stride + 20) * 4, 300, 110,
                        [](Tile) { return L"甲\n乙\n丙\n丁"; }, &cropped, stride);
    assert(!result.empty() && cropped.size() == 4 && cropped.front().box.x == 16 &&
           cropped.back().box.x == 150 && cropped.back().box.y == 52);
    auto empty = locate(pixels.data(), stride, {0, 0, 320, 30}, L"unlocated");
    assert(empty.size() == 1 && empty.front().box.w == 0);
}

static void testTiles() {
    std::vector<uint8_t> pixels(16 * 3100 * 4, 255);
    validate(pixels.data(), 8000, 4000);
    auto rejected = [](const uint8_t *p, int w, int h) {
        try { validate(p, w, h); }
        catch (const std::runtime_error &) { return true; }
        return false;
    };
    assert(rejected(nullptr, 1, 1));
    assert(rejected(pixels.data(), 0, 1));
    assert(rejected(pixels.data(), 8000, 4001));
    assert(rejected(pixels.data(), INT_MAX, INT_MAX));

    // A blank seam separates genuine repeated lines.
    std::vector<Tile> calls;
    std::vector<Located> positions;
    auto text = tiles(pixels.data(), 16, 3100, [&](Tile t) {
        calls.push_back(t);
        return L"重复";
    });
    assert(calls.size() == 3 && calls[1].y < calls[0].h && calls[2].y + calls[2].h == 3100);
    assert(text == L"重复\n重复\n重复");

    // A textured seam needs the full overlap. Only exact neighbouring
    // whole lines may be removed. An empty tile cannot replay old text.
    for (int y = 0; y < 3100; ++y) pixels[y * 16 * 4] = 0;
    calls.clear();
    text = tiles(pixels.data(), 16, 3100, [&](Tile t) {
        calls.push_back(t);
        if (calls.size() == 1) return L"A\n中文\nB";
        if (calls.size() == 2) return L"中文\nB\nC";
        return L"";
    }, &positions);
    assert(positions.size() == 4 && positions[1].text == L"中文" && positions.back().text == L"C");
    assert(calls[0].h - calls[1].y == 128 && text == L"A\n中文\nB\nC");
    append(text, L"CC\nD", true);
    assert(text == L"A\n中文\nB\nC\nCC\nD");

    calls.clear();
    tiles(pixels.data(), 3100, 16, [&](Tile t) {
        calls.push_back(t);
        return L"";
    });
    assert(calls.size() == 3 && calls[1].x < calls[0].w && calls[2].x + calls[2].w == 3100);
}

#ifdef _WIN32
static void memory(const char *stage) {
    PROCESS_MEMORY_COUNTERS_EX info{};
    info.cb = sizeof(info);
    if (GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS *>(&info), sizeof(info)))
        std::cout << stage << " private bytes " << info.PrivateUsage
                  << ", peak working set " << info.PeakWorkingSetSize << std::endl;
}

static void testRuntime() {
    constexpr int w = 480, h = 128;
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = w;
    info.bmiHeader.biHeight = -h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    void *bits = nullptr;
    HDC dc = CreateCompatibleDC(nullptr);
    auto bmp = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    assert(dc && bmp && bits);
    auto old = SelectObject(dc, bmp);
    auto font = CreateFontW(-50, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, 0, L"Arial");
    auto oldFont = SelectObject(dc, font);
    PatBlt(dc, 0, 0, w, h, WHITENESS);
    TextOutW(dc, 28, 30, L"NOTE 2026", 9);
    GdiFlush();
    auto pixels = static_cast<uint8_t *>(bits);
    for (int i = 3; i < w * h * 4; i += 4) pixels[i] = 255;
    assert(!GetModuleHandleW(L"RapidOcrOnnx.dll"));
    memory("before");
    std::vector<Located> positions;
    auto text = offline_ocr::recognize(pixels, w, h, &positions);
    assert(!positions.empty() && positions.front().box.w > 0);
    assert(positions.front().box.x >= 20 && positions.front().box.x < 60);
    memory("after recognition");
    assert(text.find(L"2026") != std::wstring::npos);
    assert(!GetModuleHandleW(L"RapidOcrOnnx.dll"));
    std::memset(pixels, 255, w * h * 4);
    assert(offline_ocr::recognize(pixels, w, h).empty());
    memory("after blank image");
    SelectObject(dc, oldFont);
    SelectObject(dc, old);
    DeleteObject(font);
    DeleteObject(bmp);
    DeleteDC(dc);
}
#endif

int main() {
    testTiles();
    testLocations();
#ifdef _WIN32
    testRuntime();
#endif
}
