#pragma once

#include "openshiina.h"

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

namespace aether::shiinario {

// Cross-platform FreeType implementation of OpenShiina's os_callbacks font hooks.
// Matches GDI metrics used by ShiinaRio games (cell height > 0, em height < 0,
// MS Gothic stand-in metrics for fixed-pitch layout, memory fonts, and gaiji).
class FreeTypeFonts {
public:
    FreeTypeFonts();
    ~FreeTypeFonts();

    FreeTypeFonts(const FreeTypeFonts &) = delete;
    FreeTypeFonts &operator=(const FreeTypeFonts &) = delete;

    void SetFallbackFontPath(const std::string &path);
    void SetCodePage(int code_page);
    void InstallCallbacks(os_callbacks &callbacks);

private:
    struct Face;
    struct Font;

    void EnsureFacesLoaded();
    void LoadFaceFile(const std::string &path);
    std::unique_ptr<Font> MakeFont(const os_font_request &request);
    Font &GetFont(int32_t handle);
    int32_t Advance(const Font &font, int32_t code) const;
    uint32_t DecodeChar(int32_t code) const;

    struct GlyphData {
        os_glyph metrics{};
        std::vector<uint8_t> bits;
    };
    GlyphData RenderGlyph(Font &font, int32_t code);
    GlyphData RenderCodePoint(Font &font, uint32_t codepoint, bool proportional, int32_t code);

    static int32_t CbCreate(void *user, const os_font_request *request);
    static void CbDelete(void *user, int32_t font);
    static void CbExtent(void *user, int32_t font, const uint8_t *text, int32_t length, int32_t *width, int32_t *height);
    static int32_t CbAscent(void *user, int32_t font);
    static int32_t CbGlyph(void *user, int32_t font, int32_t code, os_glyph *glyph, uint8_t *bits, int32_t bits_size);
    static int32_t CbAddMemory(void *user, const uint8_t *data, int32_t size);
    static void CbGaiji(void *user, int32_t count, const int32_t *codes, const char *const *texts);
    static int32_t CbFaces(void *user, uint8_t *buffer, int32_t max_count);

    void *library_ = nullptr;
    std::string fallback_font_path_;
    bool faces_loaded_ = false;
    int code_page_ = 932;
    std::vector<std::unique_ptr<Face>> faces_;
    std::vector<std::unique_ptr<Face>> memory_faces_;
    std::map<int32_t, std::unique_ptr<Font>> fonts_;
    std::unique_ptr<Font> system_font_;
    std::map<int32_t, std::string> gaiji_;
    int32_t next_id_ = 1;
};

} // namespace aether::shiinario
