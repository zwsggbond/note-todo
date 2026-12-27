#pragma once
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <iterator>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <vector>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>
#include <wincrypt.h>
#endif

namespace offline_ocr {
namespace detail {
struct Tile {
    int x, y, w, h;
};

// Prefer cutting through a few shared rows of empty background. This also
// keeps identical consecutive messages distinct. For photos/complex backgrounds
// leave a larger overlap and reconcile just the neighbouring tile boundaries.
inline int blankSeam(const uint8_t *pixels, int width, int end, int stride) {
    int run = 0;
    for (int y = end - 1; y >= end - 128; --y) {
        const auto *row = pixels + size_t(y) * stride * 4;
        bool blank = true;
        for (int i = 4; i < width * 4; i += 4) {
            if (std::abs(int(row[i]) - row[0]) > 12 || std::abs(int(row[i + 1]) - row[1]) > 12 ||
                std::abs(int(row[i + 2]) - row[2]) > 12) {
                blank = false;
                break;
            }
        }
        run = blank ? run + 1 : 0;
        if (run == 4) return y;
    }
    return -1;
}

struct Located {
    std::wstring text;
    Tile box;
};

// RapidOcrOnnx 1.2.2 only exports plain text. Match its reading order to
// horizontal contrast bands in the same tile, before overlap de-duplication.
// Do not offer image hit testing when there is no plausible one-to-one match.
inline std::vector<Located> locate(const uint8_t *pixels, int stride, Tile tile, const std::wstring &text) {
    std::vector<Located> words;
    for (size_t start = 0; start < text.size();) {
        auto end = text.find(L'\n', start);
        auto line = text.substr(start, end - start);
        if (!line.empty() && line.back() == L'\r') line.pop_back();
        words.push_back({std::move(line), {}});
        if (end == std::wstring::npos) break;
        start = end + 1;
    }
    if (words.empty()) return words;
    std::vector<int> rows(tile.h), columns(tile.w);
    auto edge = [&](int x, int y) {
        const auto *p = pixels + (size_t(tile.y + y) * stride + tile.x + x) * 4;
        return std::max({std::abs(p[0] - p[-4]), std::abs(p[1] - p[-3]), std::abs(p[2] - p[-2])}) >= 35;
    };
    for (int y = 0; y < tile.h; ++y)
        for (int x = 1; x < tile.w; ++x)
            if (edge(x, y)) ++columns[x];
    auto ink = [&](int x, int y) {
        return (tile.h < 32 || columns[x] < tile.h * .85) && edge(x, y);
    };
    for (int y = 0; y < tile.h; ++y)
        for (int x = 1; x < tile.w; ++x)
            rows[y] += ink(x, y);
    struct Band {
        int top, bottom, weight;
        std::vector<int> edges;
    };
    std::vector<Band> bands;
    for (int y = 0; y < tile.h; ++y) {
        if (rows[y] < 2) continue;
        if (bands.empty() || y - bands.back().bottom > 2) bands.push_back({y, y, 0, {}});
        auto &band = bands.back();
        band.bottom = y;
        band.weight += rows[y];
    }
    bands.erase(std::remove_if(bands.begin(), bands.end(), [](const Band &b) {
        return b.bottom - b.top < 2;
    }), bands.end());
    if (bands.empty()) return words;
    // Drop small decorative strokes if the model ignored them.
    if (bands.size() > words.size()) {
        std::stable_sort(bands.begin(), bands.end(), [](const Band &a, const Band &b) { return a.weight > b.weight; });
        bands.resize(words.size());
        std::sort(bands.begin(), bands.end(), [](const Band &a, const Band &b) { return a.top < b.top; });
    }
    struct Gap { int size; size_t band; int x; };
    std::vector<Gap> gaps;
    for (size_t i = 0; i < bands.size(); ++i) {
        auto &band = bands[i];
        const int h = band.bottom - band.top + 1;
        if (h > 240) return words;
        int last = -1;
        for (int x = 1; x < tile.w; ++x) {
            int y = band.top;
            while (y <= band.bottom && !ink(x, y)) ++y;
            if (y > band.bottom) continue;
            if (last < 0) band.edges.push_back(x);
            else if (x - last > std::max(4, h / 2)) gaps.push_back({x - last, i, x});
            last = x;
        }
        band.edges.push_back(last + 1);
    }
    if (bands.size() + gaps.size() < words.size()) return words;
    std::stable_sort(gaps.begin(), gaps.end(), [](const Gap &a, const Gap &b) { return a.size > b.size; });
    for (size_t j = 0; j < words.size() - bands.size(); ++j) {
        auto &g = gaps[j];
        auto &edges = bands[g.band].edges;
        edges.push_back(g.x - g.size + 1);
        edges.push_back(g.x);
    }
    size_t next = 0;
    for (auto &band : bands) {
        auto &edges = band.edges;
        std::sort(edges.begin(), edges.end());
        for (size_t i = 0; i + 1 < edges.size(); i += 2) {
            words[next++].box = {tile.x + edges[i], tile.y + band.top,
                                 edges[i + 1] - edges[i], band.bottom - band.top + 1};
        }
    }
    return words;
}

inline void append(std::wstring &result, const std::wstring &text, bool overlap,
                   std::vector<Located> *locations = nullptr, std::vector<Located> *next = nullptr) {
    if (text.empty()) return;
    size_t skip = 0;
    if (overlap) {
        // RapidOcrOnnx's C API returns text without bounding boxes.
        size_t end = 0;
        for (int i = 0; i < 12; ++i) {
            end = text.find(L'\n', end);
            const size_t n = end == std::wstring::npos ? text.size() : end;
            if (n > result.size()) break;
            const size_t start = result.size() - n;
            if ((!start || result[start - 1] == L'\n') && result.compare(start, n, text, 0, n) == 0)
                skip = (std::min)(n + 1, text.size());
            if (end == std::wstring::npos) break;
            ++end;
        }
    }
    if (skip == text.size()) return;
    if (locations && next) {
        const auto n = std::count(text.begin(), text.begin() + skip, L'\n');
        if (size_t(n) <= next->size())
            locations->insert(locations->end(), std::make_move_iterator(next->begin() + n),
                              std::make_move_iterator(next->end()));
    }
    if (!result.empty()) result.push_back(L'\n');
    result.append(text, skip);
}

inline void validate(const uint8_t *pixels, int width, int height) {
    if (!pixels || width <= 0 || height <= 0 || uint64_t(width) * height > 32'000'000)
        throw std::runtime_error(u8"图片无效或超过 3200 万像素，请缩小图片。");
}

template<class Detect>
std::wstring tiles(const uint8_t *pixels, int width, int height, Detect detect,
                   std::vector<Located> *locations = nullptr, int stride = 0) {
    if (!stride) stride = width;
    constexpr int side = 1536, overlap = 128;
    std::wstring result;
    bool merge = false;
    for (int y = 0; y < height;) {
        int bottom = (std::min)(y + side, height);
        const int seam = bottom == height ? -1 : blankSeam(pixels, width, bottom, stride);
        if (seam >= 0) bottom = seam + 4;
        std::wstring band;
        std::vector<Located> bandLocations;
        for (int x = 0; x < width; x += side - overlap) {
            const int w = (std::min)(side, width - x);
            Tile tile{x, y, w, bottom - y};
            std::wstring text = detect(tile);
            if (locations) {
                auto found = locate(pixels, stride, tile, text);
                append(band, text, x != 0, &bandLocations, &found);
            } else append(band, text, x != 0);
            if (x + w == width) break;
        }
        append(result, band, merge, locations, &bandLocations);
        if (bottom == height) break;
        merge = seam < 0 && !band.empty();
        y = seam < 0 ? bottom - overlap : seam;
    }
    return result;
}

#ifdef _WIN32
// ABI of RapidAI/RapidOcrOnnx 1.2.2, include/OcrLiteCApi.h (x64 CPU).
struct Params {
    int padding = 32, maxSideLen = 960;
    float boxScoreThresh = .5f, boxThresh = .3f, unClipRatio = 1.6f;
    int doAngle = 1, mostAngle = 1;
};
static_assert(sizeof(Params) == 28);

inline std::wstring uniqueName() {
    GUID guid{};
    wchar_t name[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, name, 40))
        throw std::runtime_error(u8"无法创建文字识别临时文件名。");
    return std::wstring(L"note-todo-") + name;
}

inline std::wstring directory(bool temporary) {
    std::wstring path(32768, L'\0');
    const auto size = static_cast<DWORD>(path.size());
    const DWORD n = temporary ? GetTempPathW(size, path.data()) : GetModuleFileNameW(nullptr, path.data(), size);
    if (!n || n >= size) throw std::runtime_error(u8"无法定位文字识别文件夹。");
    path.resize(n);
    auto slash = path.find_last_of(L"\\/");
    if (slash == std::wstring::npos) throw std::runtime_error(u8"文字识别文件夹路径无效。");
    path.resize(slash + 1);
    if (!temporary) path += L"ocr\\";
    return path;
}

// The library widens each path byte separately. If no ASCII short path
// exists, use a unique, session-local alias. Never change the process CWD.
class Directory {
    std::wstring original, alias;
public:
    std::string path;
    explicit Directory(bool temporary) : original(directory(temporary)) {
        std::wstring name = original;
        auto usable = [](const std::wstring &s) {
            return !s.empty() && s.size() < 190 &&
                   std::all_of(s.begin(), s.end(), [](wchar_t c) { return c < 128; });
        };
        if (!usable(name)) {
            wchar_t shortName[MAX_PATH]{};
            DWORD n = GetShortPathNameW(original.c_str(), shortName, MAX_PATH);
            if (n && n < MAX_PATH) name.assign(shortName, n);
        }
        if (!usable(name)) {
            alias = uniqueName();
            name = L"\\\\.\\" + alias + L"\\";
            original.pop_back();
        }
        for (wchar_t c : name) path.push_back(static_cast<char>(c));
        if (path.back() != '\\') path.push_back('\\');
        if (!alias.empty() && !DefineDosDeviceW(DDD_NO_BROADCAST_SYSTEM, alias.c_str(), original.c_str()))
            throw std::runtime_error(u8"无法打开识别目录，请检查路径和访问权限。");
    }
    Directory(const Directory &) = delete;
    Directory &operator=(const Directory &) = delete;
    ~Directory() {
        if (!alias.empty())
            DefineDosDeviceW(DDD_REMOVE_DEFINITION | DDD_EXACT_MATCH_ON_REMOVE | DDD_NO_BROADCAST_SYSTEM,
                             alias.c_str(), original.c_str());
    }
};

// OcrDetect accepts a filename only. Hold a write lock while OpenCV reads
// this one top-down BGRA tile, truncate and remove it on all return paths.
class TileFile {
    HANDLE handle;
public:
    std::string path;
    explicit TileFile(const Directory &dir) {
        const auto id = uniqueName();
        path = dir.path + std::string(id.begin(), id.end()) + ".bmp";
        handle = CreateFileA(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ, nullptr, CREATE_NEW,
                             FILE_ATTRIBUTE_TEMPORARY | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED, nullptr);
        if (handle == INVALID_HANDLE_VALUE)
            throw std::runtime_error(u8"无法创建识别临时文件，请检查临时目录权限。");
    }
    TileFile(const TileFile &) = delete;
    TileFile &operator=(const TileFile &) = delete;
    ~TileFile() {
        if (SetFilePointer(handle, 0, nullptr, FILE_BEGIN) != INVALID_SET_FILE_POINTER) SetEndOfFile(handle);
        CloseHandle(handle);
        DeleteFileA(path.c_str());
    }
    void write(const void *p, DWORD length) {
        DWORD done = 0;
        if (!WriteFile(handle, p, length, &done, nullptr) || done != length)
            throw std::runtime_error(u8"无法写入文字识别临时文件，请检查磁盘空间。");
    }
    void save(const uint8_t *pixels, int width, Tile t) {
        BITMAPFILEHEADER file{};
        BITMAPINFOHEADER image{};
        file.bfType = 0x4D42;
        file.bfOffBits = sizeof(file) + sizeof(image);
        file.bfSize = file.bfOffBits + t.w * t.h * 4;
        image.biSize = sizeof(image);
        image.biWidth = t.w;
        image.biHeight = -t.h;
        image.biPlanes = 1;
        image.biBitCount = 32;
        image.biCompression = BI_RGB;
        write(&file, sizeof(file));
        write(&image, sizeof(image));
        const auto *p = pixels + (size_t(t.y) * width + t.x) * 4;
        if (t.w == width) {
            write(p, t.w * t.h * 4);
        } else {
            for (int row = 0; row < t.h; ++row) write(p + size_t(row) * width * 4, t.w * 4);
        }
    }
};

inline void verify(const std::string &name, DWORD length, const char *sha256) {
    // The DLL cannot safely report malformed ONNX data across the C ABI.
    // Check before entering OcrInit, including on manually unpacked installs.
    std::vector<BYTE> bytes(length);
    HANDLE file = CreateFileA(name.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    DWORD count = 0;
    if (file != INVALID_HANDLE_VALUE) {
        LARGE_INTEGER size{};
        if (!GetFileSizeEx(file, &size) || size.QuadPart != length ||
            !ReadFile(file, bytes.data(), length, &count, nullptr))
            count = 0;
        CloseHandle(file);
    }
    BYTE hash[32]{};
    DWORD size = sizeof(hash);
    if (count == length && CryptHashCertificate2(L"SHA256", 0, nullptr, bytes.data(), length, hash, &size)) {
        static constexpr char hex[] = "0123456789abcdef";
        std::string digest;
        for (BYTE b : hash) {
            digest += hex[b >> 4];
            digest += hex[b & 15];
        }
        if (digest == sha256) return;
    }
    throw std::runtime_error(u8"离线识别组件缺失或损坏，请从完整安装包恢复 ocr 文件夹。");
}

template<class Fn>
Fn symbol(HMODULE library, const char *name) {
    auto address = GetProcAddress(library, name);
    if (!address) throw std::runtime_error(u8"离线识别组件版本不匹配。");
    Fn fn;
    static_assert(sizeof(fn) == sizeof(address));
    std::memcpy(&fn, &address, sizeof(fn));
    return fn;
}

inline std::wstring run(const uint8_t *pixels, int width, int height, std::vector<Located> *locations,
                        const std::atomic_bool *cancelled, int stride) {
    if (cancelled && *cancelled) return {};
    Directory models(false), temp(true);
    const auto dll = models.path + "RapidOcrOnnx.dll";
    const auto det = models.path + "ch_PP-OCRv3_det_infer.onnx";
    const auto cls = models.path + "ch_ppocr_mobile_v2.0_cls_infer.onnx";
    const auto rec = models.path + "ch_PP-OCRv3_rec_infer.onnx";
    const auto keys = models.path + "ppocr_keys_v1.txt";
    verify(dll, 16741888, "4a6410864e77b6b093d5912b7de07f026fc8021ac8bf083c49c657a9b1d20733");
    verify(det, 2432880, "3439588c030faea393a54515f51e983d8e155b19a2e8aba7891934c1cf0de526");
    verify(cls, 585532, "e47acedf663230f8863ff1ab0e64dd2d82b838fceb5957146dab185a89d6215c");
    verify(rec, 10690752, "897a3ededb38fee0dae2c1ccee38241f37df202c9509e3abca02e9217c5ee615");
    verify(keys, 26249, "28b2362ad4ab2dc38769aa72feb535e3a9ddb3fd2a7585a05920e6393b1dc7f7");

    std::unique_ptr<std::remove_pointer_t<HMODULE>, decltype(&FreeLibrary)> library(
        LoadLibraryExW((directory(false) + L"RapidOcrOnnx.dll").c_str(), nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32),
        FreeLibrary);
    if (!library) throw std::runtime_error(u8"无法加载离线文字识别组件。");
    const auto init = symbol<void *(*)(const char *, const char *, const char *, const char *, int)>(library.get(), "OcrInit");
    const auto detect = symbol<char (*)(void *, const char *, const char *, Params *)>(library.get(), "OcrDetect");
    const auto length = symbol<int (*)(void *)>(library.get(), "OcrGetLen");
    const auto result = symbol<char (*)(void *, char *, int)>(library.get(), "OcrGetResult");
    auto destroy = symbol<void (*)(void *)>(library.get(), "OcrDestroy");
    std::unique_ptr<void, decltype(destroy)> session(init(det.c_str(), cls.c_str(), rec.c_str(), keys.c_str(), 2), destroy);
    if (!session) throw std::runtime_error(u8"无法初始化离线文字识别。");
    return tiles(pixels, width, height, [&](Tile tile) -> std::wstring {
        if (cancelled && *cancelled) throw std::runtime_error("OCR cancelled");
        Params params;
        {
            TileFile file(temp);
            file.save(pixels, stride, tile);
            if (!detect(session.get(), "", file.path.c_str(), &params)) return {};
        }
        int size = length(session.get());
        if (size < 2 || size > 4'000'000) throw std::runtime_error(u8"文字识别结果长度异常。");
        // 1.2.2 returns the byte count narrowed to char, which wraps at 256.
        // It replaces the final newline with NUL. Never read a previous result
        // after OcrDetect returned false.
        std::string utf8(size, '\0');
        result(session.get(), utf8.data(), size);
        const auto end = utf8.find('\0');
        if (end == std::string::npos) throw std::runtime_error(u8"文字识别结果不完整。");
        const int n = static_cast<int>(end);
        if (!n) return {};
        std::wstring text(n, L'\0');
        const int chars = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), n, text.data(), n);
        if (!chars) throw std::runtime_error(u8"无法解码文字识别结果。");
        text.resize(chars);
        const auto first = text.find_first_not_of(L"\r\n \t");
        if (first == std::wstring::npos) return {};
        return text.substr(first, text.find_last_not_of(L"\r\n \t") - first + 1);
    }, locations, stride);
}
#endif
} // namespace detail

#ifdef _WIN32
inline std::wstring recognize(const uint8_t *bgra, int width, int height,
                              std::vector<detail::Located> *locations = nullptr, const std::atomic_bool *cancelled = nullptr,
                              int stride = 0) {
    detail::validate(bgra, width, height);
    if (!stride) stride = width;
    if (stride < width) throw std::runtime_error(u8"图片行宽无效。");
    try {
        return detail::run(bgra, width, height, locations, cancelled, stride);
    } catch (const std::runtime_error &) {
        throw;
    } catch (...) {
        throw std::runtime_error(u8"本机文字识别失败，请尝试较小的图片。");
    }
}
#endif
} // namespace offline_ocr
