#include "freetype_fonts.h"
#include "utf8_path.h"

#include "text/Text.h"
#include "text/Unicode.h"

#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_SFNT_NAMES_H
#include FT_SYNTHESIS_H

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>

namespace aether::shiinario {
namespace {

constexpr float kStandInAscent = 0.859f;
constexpr float kStandInAverageWidth = 0.5f;

FT_Library AsFt(void *ptr) {
    return static_cast<FT_Library>(ptr);
}

bool IsDbcsLead(int code_page, uint8_t b) {
    if (code_page == 936 || code_page == 950) {
        return b >= 0x81 && b <= 0xFE;
    }
    // Shift-JIS (CP932)
    return (b >= 0x81 && b <= 0x9F) || (b >= 0xE0 && b <= 0xFC);
}

std::string TrimSpaces(std::string text) {
    while (!text.empty() && text.back() == ' ') text.pop_back();
    while (!text.empty() && text.front() == ' ') text.erase(text.begin());
    return text;
}

std::vector<std::string> ExtractFamilyNames(FT_Face face) {
    std::vector<std::string> names;
    auto add = [&](std::string name) {
        if (!name.empty() && std::find(names.begin(), names.end(), name) == names.end()) {
            names.push_back(std::move(name));
        }
    };
    if (face->family_name) {
        add(face->family_name);
    }
    const FT_UInt count = FT_Get_Sfnt_Name_Count(face);
    for (FT_UInt k = 0; k < count; ++k) {
        FT_SfntName sfnt{};
        if (FT_Get_Sfnt_Name(face, k, &sfnt) != 0 || (sfnt.name_id != 1 && sfnt.name_id != 16)) {
            continue;
        }
        std::string utf8;
        if (sfnt.platform_id == 0 || sfnt.platform_id == 3) {
            std::u32string text;
            for (FT_UInt i = 0; i + 1 < sfnt.string_len; i += 2) {
                char32_t ch = static_cast<char32_t>((sfnt.string[i] << 8) | sfnt.string[i + 1]);
                if (ch >= 0xD800 && ch < 0xDC00 && i + 3 < sfnt.string_len) {
                    const char32_t low = static_cast<char32_t>((sfnt.string[i + 2] << 8) | sfnt.string[i + 3]);
                    if (low >= 0xDC00 && low < 0xE000) {
                        ch = 0x10000 + ((ch - 0xD800) << 10) + (low - 0xDC00);
                        i += 2;
                    }
                }
                text.push_back(ch);
            }
            utf8 = openshiina::Text::CodePointsToUtf8(text);
        } else if (sfnt.platform_id == 1 && sfnt.encoding_id == 0) {
            for (FT_UInt i = 0; i < sfnt.string_len; ++i) {
                if (sfnt.string[i] < 0x80) utf8.push_back(static_cast<char>(sfnt.string[i]));
            }
        }
        add(std::move(utf8));
    }
    return names;
}

std::vector<std::string> PlatformFallbackFonts() {
#if defined(_WIN32)
    return {
        "C:/Windows/Fonts/msgothic.ttc",
        "C:/Windows/Fonts/meiryo.ttc",
        "C:/Windows/Fonts/YuGothM.ttc",
        "C:/Windows/Fonts/segoeui.ttf",
    };
#elif defined(__APPLE__) && !TARGET_OS_IPHONE
    return {
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
        "/System/Library/Fonts/AppleSDGothicNeo.ttc",
        "/Library/Fonts/Arial Unicode.ttf",
    };
#elif defined(__ANDROID__)
    return {
        "/system/fonts/NotoSansCJK-Regular.ttc",
        "/system/fonts/NotoSansJP-Regular.otf",
        "/system/fonts/DroidSansFallback.ttf",
        "/system/fonts/Roboto-Regular.ttf",
    };
#elif defined(__linux__)
    return {
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/opentype/ipafont-gothic/ipag.ttf",
        "/usr/share/fonts/truetype/fonts-japanese-gothic.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    };
#else
    return {};
#endif
}

} // namespace

struct FreeTypeFonts::Face {
    FT_Face ft = nullptr;
    std::vector<std::string> families;
    std::vector<uint8_t> bytes;
};

struct FreeTypeFonts::Font {
    Face *own = nullptr;
    float size = 16.0f;
    float scale_x = 1.0f;
    bool bold = false;
    bool italic = false;
    int32_t ascent = 14;
    int32_t descent = 2;
    std::map<int32_t, GlyphData> glyphs;
};

FreeTypeFonts::FreeTypeFonts() {
    FT_Library lib = nullptr;
    if (FT_Init_FreeType(&lib) == 0) {
        library_ = lib;
    }
    os_font_request sys{};
    sys.height = 16;
    sys.weight = 700;
    sys.face = "System";
    system_font_ = MakeFont(sys);
}

FreeTypeFonts::~FreeTypeFonts() {
    for (auto *list : {&faces_, &memory_faces_}) {
        for (auto &face : *list) {
            if (face && face->ft) FT_Done_Face(face->ft);
        }
    }
    if (library_) {
        FT_Done_FreeType(AsFt(library_));
        library_ = nullptr;
    }
}

void FreeTypeFonts::SetFallbackFontPath(const std::string &path) {
    if (fallback_font_path_ == path) return;
    fallback_font_path_ = path;
    // Allow lazy reload on next glyph/extent call so the newly configured font leads.
    faces_loaded_ = false;
    for (auto &face : faces_) {
        if (face && face->ft) FT_Done_Face(face->ft);
    }
    faces_.clear();
    for (auto &[id, font] : fonts_) {
        if (font && !font->own) font->glyphs.clear();
    }
    if (system_font_ && !system_font_->own) system_font_->glyphs.clear();
}

void FreeTypeFonts::SetCodePage(int code_page) {
    if (code_page_ == code_page) return;
    code_page_ = code_page;
    for (auto &[id, font] : fonts_) {
        if (font) font->glyphs.clear();
    }
    if (system_font_) system_font_->glyphs.clear();
}

void FreeTypeFonts::LoadFaceFile(const std::string &path) {
    if (!library_ || path.empty()) return;
    std::error_code ec;
    const auto fs_path = PathFromUtf8(path);
    if (!std::filesystem::is_regular_file(fs_path, ec)) return;
    std::ifstream in(fs_path, std::ios::binary | std::ios::ate);
    if (!in) return;
    const auto size = in.tellg();
    if (size <= 0 || size > 64 * 1024 * 1024) return;
    in.seekg(0, std::ios::beg);
    auto face = std::make_unique<Face>();
    face->bytes.resize(static_cast<size_t>(size));
    if (!in.read(reinterpret_cast<char *>(face->bytes.data()), size)) return;
    if (FT_New_Memory_Face(AsFt(library_), face->bytes.data(), static_cast<FT_Long>(face->bytes.size()), 0, &face->ft) != 0) {
        return;
    }
    face->families = ExtractFamilyNames(face->ft);
    faces_.push_back(std::move(face));
}

void FreeTypeFonts::EnsureFacesLoaded() {
    if (faces_loaded_ || !library_) return;
    faces_loaded_ = true;
    if (!fallback_font_path_.empty()) {
        LoadFaceFile(fallback_font_path_);
    }
    for (const auto &candidate : PlatformFallbackFonts()) {
        LoadFaceFile(candidate);
        if (!faces_.empty() && fallback_font_path_.empty()) {
            // One working fallback face is enough when no explicit font was supplied.
            break;
        }
    }
}

void FreeTypeFonts::InstallCallbacks(os_callbacks &callbacks) {
    callbacks.font_create = &FreeTypeFonts::CbCreate;
    callbacks.font_delete = &FreeTypeFonts::CbDelete;
    callbacks.font_extent = &FreeTypeFonts::CbExtent;
    callbacks.font_ascent = &FreeTypeFonts::CbAscent;
    callbacks.font_glyph = &FreeTypeFonts::CbGlyph;
    callbacks.font_add_memory = &FreeTypeFonts::CbAddMemory;
    callbacks.font_gaiji = &FreeTypeFonts::CbGaiji;
    callbacks.font_faces = &FreeTypeFonts::CbFaces;
}

std::unique_ptr<FreeTypeFonts::Font> FreeTypeFonts::MakeFont(const os_font_request &request) {
    auto font = std::make_unique<Font>();
    font->bold = request.weight >= 600;
    font->italic = request.italic != 0;
    const std::string family = request.face ? TrimSpaces(request.face) : std::string();
    for (auto &face : memory_faces_) {
        for (const auto &name : face->families) {
            if (openshiina::Text::EqualsIgnoreCase(name, family)) {
                font->own = face.get();
                break;
            }
        }
        if (font->own) break;
    }
    if (font->own) {
        FT_Face ft = font->own->ft;
        const float units = static_cast<float>(std::max<FT_UShort>(1, ft->units_per_EM));
        const float cell = static_cast<float>(std::max<FT_Short>(1, static_cast<FT_Short>(ft->ascender - ft->descender)));
        font->size = request.height > 0 ? request.height * units / cell
                   : request.height < 0 ? static_cast<float>(-request.height)
                                        : 16.0f;
        if (request.width > 0) {
            font->scale_x = request.width / (font->size * kStandInAverageWidth);
        }
        font->ascent = static_cast<int32_t>(std::lround(ft->ascender * font->size / units));
        font->descent = static_cast<int32_t>(std::lround(-ft->descender * font->size / units));
        return font;
    }
    const float em = request.height > 0 ? static_cast<float>(request.height)
                   : request.height < 0 ? static_cast<float>(-request.height)
                                        : 16.0f;
    font->size = em;
    if (request.width > 0) {
        font->scale_x = request.width / (em * kStandInAverageWidth);
    }
    font->ascent = static_cast<int32_t>(std::lround(em * kStandInAscent));
    font->descent = static_cast<int32_t>(std::lround(em)) - font->ascent;
    return font;
}

FreeTypeFonts::Font &FreeTypeFonts::GetFont(int32_t handle) {
    if (handle != 0) {
        const auto it = fonts_.find(handle);
        if (it != fonts_.end() && it->second) return *it->second;
    }
    return *system_font_;
}

int32_t FreeTypeFonts::Advance(const Font &font, int32_t code) const {
    return static_cast<int32_t>(std::lround(font.size * (code > 0xFF ? 1.0f : kStandInAverageWidth) * font.scale_x));
}

uint32_t FreeTypeFonts::DecodeChar(int32_t code) const {
    const uint8_t bytes[2] = {static_cast<uint8_t>((code >> 8) & 0xFF), static_cast<uint8_t>(code & 0xFF)};
    const uint8_t *raw = code > 0xFF ? bytes : bytes + 1;
    const size_t length = code > 0xFF ? 2 : 1;
    const std::string utf8 = code_page_ == 932
        ? openshiina::Text::Cp932ToUtf8(raw, length)
        : openshiina::Text::CodePageToUtf8(code_page_, raw, length);
    const auto cps = openshiina::Text::Utf8ToCodePoints(utf8);
    return cps.empty() ? '?' : static_cast<uint32_t>(cps.front());
}

FreeTypeFonts::GlyphData FreeTypeFonts::RenderCodePoint(Font &font, uint32_t codepoint, bool proportional, int32_t code) {
    EnsureFacesLoaded();
    const int32_t cell = proportional ? 0 : Advance(font, code);
    GlyphData blank{};
    blank.metrics.cell_inc_x = cell;

    FT_Face face = nullptr;
    FT_UInt index = 0;
    if (font.own && (index = FT_Get_Char_Index(font.own->ft, codepoint)) != 0) {
        face = font.own->ft;
    }
    for (size_t k = 0; !face && k < faces_.size(); ++k) {
        if ((index = FT_Get_Char_Index(faces_[k]->ft, codepoint)) != 0) {
            face = faces_[k]->ft;
        }
    }
    if (!face) return blank;

    FT_Set_Pixel_Sizes(face, 0, static_cast<FT_UInt>(std::max(1L, std::lround(font.size))));
    FT_Matrix matrix{
        static_cast<FT_Fixed>(font.scale_x * 0x10000),
        (font.italic && !(face->style_flags & FT_STYLE_FLAG_ITALIC)) ? static_cast<FT_Fixed>(0x3333) : 0,
        0,
        0x10000,
    };
    FT_Set_Transform(face, &matrix, nullptr);
    if (FT_Load_Glyph(face, index, FT_LOAD_NO_BITMAP | FT_LOAD_TARGET_NORMAL) != 0) {
        return blank;
    }
    if (font.bold && !(face->style_flags & FT_STYLE_FLAG_BOLD)) {
        FT_GlyphSlot_Embolden(face->glyph);
    }
    const int32_t own_advance = static_cast<int32_t>(std::lround(face->glyph->advance.x / 64.0));
    const int32_t advance = proportional ? own_advance : cell;
    blank.metrics.cell_inc_x = advance;
    if (FT_Render_Glyph(face->glyph, FT_RENDER_MODE_NORMAL) != 0) {
        return blank;
    }

    const FT_Bitmap &bitmap = face->glyph->bitmap;
    const int32_t width = static_cast<int32_t>(bitmap.width);
    const int32_t height = static_cast<int32_t>(bitmap.rows);
    int32_t x0 = width, x1 = -1, y0 = height, y1 = -1;
    for (int32_t y = 0; y < height; ++y) {
        for (int32_t x = 0; x < width; ++x) {
            if (bitmap.buffer[y * bitmap.pitch + x] != 0) {
                x0 = std::min(x0, x);
                x1 = std::max(x1, x);
                y0 = std::min(y0, y);
                y1 = std::max(y1, y);
            }
        }
    }
    if (x1 < 0) return blank;

    GlyphData out{};
    out.metrics.black_box_x = x1 - x0 + 1;
    out.metrics.black_box_y = y1 - y0 + 1;
    out.metrics.pitch = (out.metrics.black_box_x + 3) & ~3;
    out.bits.assign(static_cast<size_t>(out.metrics.pitch) * static_cast<size_t>(out.metrics.black_box_y), 0);
    for (int32_t y = 0; y < out.metrics.black_box_y; ++y) {
        for (int32_t x = 0; x < out.metrics.black_box_x; ++x) {
            const uint8_t alpha = bitmap.buffer[(y0 + y) * bitmap.pitch + x0 + x];
            out.bits[static_cast<size_t>(y * out.metrics.pitch + x)] = static_cast<uint8_t>((alpha * 64 + 127) / 255);
        }
    }
    out.metrics.origin_x = face->glyph->bitmap_left + x0 + (proportional ? 0 : (cell - own_advance) / 2);
    out.metrics.origin_y = face->glyph->bitmap_top - y0;
    out.metrics.cell_inc_x = advance;
    out.metrics.cell_inc_y = 0;
    return out;
}

FreeTypeFonts::GlyphData FreeTypeFonts::RenderGlyph(Font &font, int32_t code) {
    const auto cached = font.glyphs.find(code);
    if (cached != font.glyphs.end()) return cached->second;

    const auto g_it = gaiji_.find(code);
    if (g_it != gaiji_.end()) {
        const auto cps = openshiina::Text::Utf8ToCodePoints(g_it->second);
        if (cps.empty()) {
            GlyphData empty{};
            return font.glyphs[code] = empty;
        }
        if (cps.size() == 1) {
            return font.glyphs[code] = RenderCodePoint(font, static_cast<uint32_t>(cps.front()), true, code);
        }
        // Compose multiple gaiji codepoints side by side.
        std::vector<GlyphData> parts;
        parts.reserve(cps.size());
        int32_t pen_x = 0;
        int32_t left = 0, top = 0, right = 0, bottom = 0;
        bool has_ink = false;
        for (char32_t cp : cps) {
            auto part = RenderCodePoint(font, static_cast<uint32_t>(cp), true, code);
            if (part.metrics.black_box_x > 0 && part.metrics.black_box_y > 0) {
                const int32_t pl = pen_x + part.metrics.origin_x;
                const int32_t pt = part.metrics.origin_y;
                const int32_t pr = pl + part.metrics.black_box_x;
                const int32_t pb = pt - part.metrics.black_box_y;
                if (!has_ink) {
                    left = pl; top = pt; right = pr; bottom = pb;
                    has_ink = true;
                } else {
                    left = std::min(left, pl);
                    top = std::max(top, pt);
                    right = std::max(right, pr);
                    bottom = std::min(bottom, pb);
                }
            }
            pen_x += part.metrics.cell_inc_x;
            parts.push_back(std::move(part));
        }
        GlyphData composed{};
        composed.metrics.cell_inc_x = pen_x;
        if (has_ink) {
            composed.metrics.black_box_x = right - left;
            composed.metrics.black_box_y = top - bottom;
            composed.metrics.pitch = (composed.metrics.black_box_x + 3) & ~3;
            composed.metrics.origin_x = left;
            composed.metrics.origin_y = top;
            composed.bits.assign(static_cast<size_t>(composed.metrics.pitch) * static_cast<size_t>(composed.metrics.black_box_y), 0);
            int32_t cur_x = 0;
            for (const auto &part : parts) {
                for (int32_t y = 0; y < part.metrics.black_box_y; ++y) {
                    for (int32_t x = 0; x < part.metrics.black_box_x; ++x) {
                        const int32_t dx = cur_x + part.metrics.origin_x + x - left;
                        const int32_t dy = top - (part.metrics.origin_y - y);
                        uint8_t &dst = composed.bits[static_cast<size_t>(dy * composed.metrics.pitch + dx)];
                        dst = std::max(dst, part.bits[static_cast<size_t>(y * part.metrics.pitch + x)]);
                    }
                }
                cur_x += part.metrics.cell_inc_x;
            }
        }
        return font.glyphs[code] = std::move(composed);
    }

    return font.glyphs[code] = RenderCodePoint(font, DecodeChar(code), font.own != nullptr, code);
}

int32_t FreeTypeFonts::CbCreate(void *user, const os_font_request *request) {
    if (!user || !request) return 0;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    const int32_t id = self.next_id_++;
    self.fonts_[id] = self.MakeFont(*request);
    return id;
}

void FreeTypeFonts::CbDelete(void *user, int32_t font) {
    if (!user) return;
    static_cast<FreeTypeFonts *>(user)->fonts_.erase(font);
}

void FreeTypeFonts::CbExtent(void *user, int32_t font_handle, const uint8_t *text, int32_t length, int32_t *width, int32_t *height) {
    if (!user) return;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    Font &font = self.GetFont(font_handle);
    int32_t total_width = 0;
    if (text && length > 0) {
        for (int32_t i = 0; i < length; ++i) {
            int32_t code = text[i];
            if (IsDbcsLead(self.code_page_, static_cast<uint8_t>(code)) && i + 1 < length) {
                code = (code << 8) | text[++i];
            }
            const bool is_gaiji = self.gaiji_.count(code) != 0;
            total_width += (font.own || is_gaiji) ? self.RenderGlyph(font, code).metrics.cell_inc_x : self.Advance(font, code);
        }
    }
    if (width) *width = total_width;
    if (height) *height = font.ascent + font.descent;
}

int32_t FreeTypeFonts::CbAscent(void *user, int32_t font_handle) {
    if (!user) return 0;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    return self.GetFont(font_handle).ascent;
}

int32_t FreeTypeFonts::CbGlyph(void *user, int32_t font_handle, int32_t code, os_glyph *glyph, uint8_t *bits, int32_t bits_size) {
    if (!user) return 0;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    Font &font = self.GetFont(font_handle);
    const GlyphData data = self.RenderGlyph(font, code);
    if (glyph) *glyph = data.metrics;
    const int32_t needed = static_cast<int32_t>(data.bits.size());
    if (bits && bits_size >= needed && needed > 0) {
        std::memcpy(bits, data.bits.data(), static_cast<size_t>(needed));
    }
    return needed;
}

int32_t FreeTypeFonts::CbAddMemory(void *user, const uint8_t *data, int32_t size) {
    if (!user || !data || size <= 0) return 0;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    if (!self.library_) return 0;
    int32_t added = 0;
    for (FT_Long index = 0; index < 64; ++index) {
        auto face = std::make_unique<Face>();
        face->bytes.assign(data, data + size);
        if (FT_New_Memory_Face(AsFt(self.library_), face->bytes.data(), static_cast<FT_Long>(face->bytes.size()), index, &face->ft) != 0) {
            break;
        }
        face->families = ExtractFamilyNames(face->ft);
        const FT_Long total_faces = face->ft->num_faces;
        self.memory_faces_.push_back(std::move(face));
        ++added;
        if (index + 1 >= total_faces) break;
    }
    return added;
}

void FreeTypeFonts::CbGaiji(void *user, int32_t count, const int32_t *codes, const char *const *texts) {
    if (!user) return;
    auto &self = *static_cast<FreeTypeFonts *>(user);
    self.gaiji_.clear();
    if (codes && texts && count > 0) {
        for (int32_t i = 0; i < count; ++i) {
            self.gaiji_[codes[i]] = texts[i] ? texts[i] : "";
        }
    }
    for (auto &[id, font] : self.fonts_) {
        if (font) font->glyphs.clear();
    }
    if (self.system_font_) self.system_font_->glyphs.clear();
}

int32_t FreeTypeFonts::CbFaces(void *user, uint8_t *buffer, int32_t max_count) {
    (void)user;
    if (buffer && max_count > 0) {
        const std::string face_sjis = openshiina::Text::Utf8ToCp932("ＭＳ ゴシック");
        std::memset(buffer, 0, 32);
        std::memcpy(buffer, face_sjis.data(), std::min<size_t>(face_sjis.size(), 31));
    }
    return 1;
}

} // namespace aether::shiinario
