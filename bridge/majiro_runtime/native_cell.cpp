#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_TRUETYPE_TABLES_H
#include <algorithm>
#include <cstdint>
#include <new>

namespace {
    struct Face {
        FT_Library library{};
        FT_Face face{};
        int height{}, baseline{}, ppem{};
        bool heavy{}, proportional{};
        ~Face() {
            if(face)
                FT_Done_Face(face);
            if(library)
                FT_Done_FreeType(library);
        }
    };
} // namespace

extern "C" void *majiro_cell_open(const uint8_t *font, size_t length,
                                  uint32_t index, int width, int height,
                                  bool heavy, bool proportional, void *metrics) {
    if(!font || !length || length > 128U * 1024 * 1024 || width <= 0 ||
       width > 4096 || height < 4 || height > 4096)
        return nullptr;
    auto *cell = new(std::nothrow) Face;
    if(!cell)
        return nullptr;
    if(FT_Init_FreeType(&cell->library) ||
       FT_New_Memory_Face(cell->library, font, static_cast<FT_Long>(length),
                          index, &cell->face)) {
        delete cell;
        return nullptr;
    }
    FT_Face face = cell->face;
    const auto *os2 =
        static_cast<const TT_OS2 *>(FT_Get_Sfnt_Table(face, ft_sfnt_os2));
    if(!os2 || !face->units_per_EM || !os2->xAvgCharWidth ||
       !(os2->usWinAscent + os2->usWinDescent)) {
        delete cell;
        return nullptr;
    }
    const int em = face->units_per_EM;
    const int cell_units = os2->usWinAscent + os2->usWinDescent;
    const auto *primary = static_cast<const Face *>(metrics);
    const int ppem = primary ? primary->ppem :
        std::max(1, proportional ? height * 96 / 100 : height * em / cell_units);
    const int average = static_cast<int>(std::max<int64_t>(
        1, (int64_t(ppem) * os2->xAvgCharWidth + em / 2) / em));
    const int logical_width = width + ((height / 4) % 2 ? 2 : 0);
    if(FT_Set_Pixel_Sizes(face, ppem, ppem)) {
        delete cell;
        return nullptr;
    }
    FT_Matrix stretch = { static_cast<FT_Fixed>((int64_t(logical_width) << 16) /
                                                average),
                          0, 0, 65536 };
    if(!proportional)
        FT_Set_Transform(face, &stretch, nullptr);
    cell->ppem = ppem;
    cell->baseline = primary ? primary->baseline :
        (ppem * int(os2->usWinAscent) + (proportional ? 0 : em / 2)) / em;
    cell->proportional = proportional;
    cell->height = height / 4;
    cell->heavy = heavy;
    return cell;
}

extern "C" int majiro_cell_render(void *handle, uint32_t codepoint, int source_width,
                                  uint8_t *out, size_t capacity) {
    auto *cell = static_cast<Face *>(handle);
    if(!cell || !out || !FT_Get_Char_Index(cell->face, codepoint) ||
       FT_Load_Char(cell->face, codepoint,
                    FT_LOAD_NO_BITMAP | FT_LOAD_TARGET_MONO) ||
       FT_Render_Glyph(cell->face->glyph, FT_RENDER_MODE_MONO))
        return 0;
    const FT_GlyphSlot g = cell->face->glyph;
    // The proportional GDI mapper centers text with the design advance.
    // Monochrome hinting can change the bitmap and its hinted advance.
    const int advance = cell->proportional ? int((g->linearHoriAdvance + 32768) >> 16) :
                                            int((g->advance.x + 32) / 64);
    const int minimum = source_width == 2 ? (cell->ppem + 3) / 4 : 1;
    const int w = std::max(minimum, (advance + 3) / 4 - int(source_width == 1));
    const int h = cell->height;
    if(w <= 0 || size_t(w) * h > capacity)
        return 0;
    const int left = 2 * w - advance / 2 + g->bitmap_left;
    const int top = cell->baseline - g->bitmap_top;
    const auto ink = [&](int x, int y) {
        x -= left;
        y -= top;
        if(x < 0 || y < 0 || unsigned(x) >= g->bitmap.width ||
           unsigned(y) >= g->bitmap.rows)
            return false;
        return (g->bitmap.buffer[y * g->bitmap.pitch + x / 8] &
                (0x80 >> (x % 8))) != 0;
    };
    for(int y = 0; y < h; ++y)
        for(int x = 0; x < w; ++x) {
            unsigned weight = 0;
            for(int dy = 0; dy < 4; ++dy)
                for(int dx = 0; dx < 4; ++dx) {
                    const int xx = 4 * x + dx, yy = 4 * y + dy;
                    if(ink(xx - 1, yy - 1) ||
                       (cell->heavy &&
                        (ink(xx + 1, yy - 1) || ink(xx - 1, yy + 1) ||
                         ink(xx + 1, yy + 1))))
                        weight +=
                            1 + ((dx == 1 || dx == 2) && (dy == 1 || dy == 2));
                }
            out[y * w + x] = uint8_t((20 - weight) * 255 / 20);
        }
    return w;
}

extern "C" void majiro_cell_close(void *handle) {
    delete static_cast<Face *>(handle);
}
