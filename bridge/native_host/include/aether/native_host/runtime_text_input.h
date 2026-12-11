#pragma once

#include "engine_api.h"

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// The host uses the runtime surface coordinate system and UTF-16 offsets.
// For an editable KAG layer, selection_start is the anchor and selection_end
// is the caret. Text is borrowed until the next read, edit or reset.
typedef struct aether_runtime_text_input_state {
    uint64_t revision;
    bool ime_active;
    int32_t ime_mode;
    bool attention_point_valid;
    int32_t attention_x;
    int32_t attention_y;
    bool text_available;
    bool can_edit;
    const char *text_utf8;
    size_t text_utf8_bytes;
    int32_t selection_start;
    int32_t selection_end;
} aether_runtime_text_input_state;

typedef struct aether_runtime_text_edit {
    uint64_t revision;
    int32_t replace_start;
    int32_t replace_end;
    const char *replacement_utf8;
    size_t replacement_utf8_bytes;
    int32_t selection_start;
    int32_t selection_end;
} aether_runtime_text_edit;

#ifdef __cplusplus
}

#include <memory>
#include <string>

namespace aether::native_host {

// Call on the engine owner thread for a running session. Reset
// before closing it so no focused script objects survive engine destruction.
class RuntimeTextInput final {
public:
    bool Read(engine_handle_t engine, aether_runtime_text_input_state *state);
    // Use -1 for all four offsets to commit direct typing to an attention
    // point where the runtime does not expose an editable KAG layer.
    bool Edit(engine_handle_t engine, const aether_runtime_text_edit *edit);
    // Provider v1 can report text focus without exposing the game field.
    bool ReadDirect(engine_handle_t engine, aether_runtime_text_input_state *state);
    bool EditDirect(engine_handle_t engine, const aether_runtime_text_edit *edit);
    void Reset();

private:
    aether_runtime_text_input_state state_{};
    std::string text_;
    std::shared_ptr<void> editor_;
    int32_t raw_anchor_ = 0;
    int32_t raw_caret_ = 0;
};

} // namespace aether::native_host
#endif
