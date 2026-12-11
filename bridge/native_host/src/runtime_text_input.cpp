#include "aether/native_host/runtime_text_input.h"

#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_TEXT_INPUT)
#include "flutter_text_editor.h"
#endif

#include <algorithm>
#include <limits>
#include <string_view>

namespace aether::native_host {

namespace {

bool DecodeUtf8(std::string_view input, std::u16string &output) {
    for (size_t i = 0; i < input.size();) {
        const auto first = static_cast<uint8_t>(input[i++]);
        uint32_t scalar = first;
        unsigned extra = 0;
        uint32_t minimum = 0;
        if (first >= 0xf0 && first <= 0xf4) {
            scalar = first & 0x07;
            extra = 3;
            minimum = 0x10000;
        } else if (first >= 0xe0 && first <= 0xef) {
            scalar = first & 0x0f;
            extra = 2;
            minimum = 0x800;
        } else if (first >= 0xc2 && first <= 0xdf) {
            scalar = first & 0x1f;
            extra = 1;
            minimum = 0x80;
        } else if (first > 0x7f) {
            return false;
        }
        if (extra > input.size() - i) return false;
        for (unsigned j = 0; j < extra; ++j) {
            const auto byte = static_cast<uint8_t>(input[i++]);
            if ((byte & 0xc0) != 0x80) return false;
            scalar = (scalar << 6) | (byte & 0x3f);
        }
        if (scalar < minimum || scalar > 0x10ffff ||
            (scalar >= 0xd800 && scalar <= 0xdfff)) return false;
        if (scalar > 0xffff) {
            scalar -= 0x10000;
            output.push_back(static_cast<char16_t>(0xd800 | (scalar >> 10)));
            output.push_back(static_cast<char16_t>(0xdc00 | (scalar & 0x3ff)));
        } else {
            output.push_back(static_cast<char16_t>(scalar));
        }
    }
    return true;
}

bool IsHighSurrogate(char16_t unit) {
    return unit >= 0xd800 && unit <= 0xdbff;
}

bool IsLowSurrogate(char16_t unit) {
    return unit >= 0xdc00 && unit <= 0xdfff;
}

#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_TEXT_INPUT)
int32_t ScalarOffsetToUtf16(std::u16string_view text, int32_t scalar_offset) {
    size_t offset = 0;
    for (int32_t index = 0; index < scalar_offset && offset < text.size(); ++index) {
        offset += IsHighSurrogate(text[offset]) ? 2 : 1;
    }
    return static_cast<int32_t>(offset);
}

int32_t ClampToScalarBoundary(std::u16string_view text, int32_t offset) {
    if (offset > 0 && static_cast<size_t>(offset) < text.size() &&
        IsHighSurrogate(text[offset - 1]) && IsLowSurrogate(text[offset])) --offset;
    return offset;
}
#endif

bool SendDirectText(engine_handle_t engine, std::u16string_view replacement) {
    // The legacy input queue can hold 512 events. The caller already checked
    // that it is empty so a text commit cannot evict a preceding pointer/key.
    size_t scalar_count = 0;
    for (char16_t unit : replacement) scalar_count += !IsLowSurrogate(unit);
    if (scalar_count == 0 || scalar_count > 512) return false;
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = ENGINE_INPUT_EVENT_TEXT_INPUT;
    for (size_t index = 0; index < replacement.size();) {
        uint32_t scalar = replacement[index++];
        if (IsHighSurrogate(static_cast<char16_t>(scalar))) {
            scalar = 0x10000 + ((scalar - 0xd800) << 10) + (replacement[index++] - 0xdc00);
        }
        event.unicode_codepoint = scalar;
        if (engine_send_input(engine, &event) != ENGINE_RESULT_OK) return false;
    }
    return true;
}

} // namespace

bool RuntimeTextInput::ReadDirect(engine_handle_t engine, aether_runtime_text_input_state *state) {
    if (!engine || !state) return false;
    engine_text_input_state_t source{};
    source.struct_size = sizeof(source);
    if (engine_get_text_input_state(engine, &source) != ENGINE_RESULT_OK) {
        Reset();
        return false;
    }
    aether_runtime_text_input_state next{};
    next.ime_active = source.ime_active != 0;
    next.ime_mode = source.ime_mode;
    next.attention_point_valid = source.attention_point_valid != 0;
    next.attention_x = source.attention_x;
    next.attention_y = source.attention_y;
    next.revision = state_.revision;
    if (!next.revision || next.ime_active != state_.ime_active || next.ime_mode != state_.ime_mode ||
        next.attention_point_valid != state_.attention_point_valid) ++next.revision;
    *state = state_ = next;
    return true;
}

bool RuntimeTextInput::EditDirect(engine_handle_t engine, const aether_runtime_text_edit *edit) {
    if (!edit || !edit->replacement_utf8 || edit->replacement_utf8_bytes == 0 ||
        edit->replace_start != -1 || edit->replace_end != -1 ||
        edit->selection_start != -1 || edit->selection_end != -1) return false;
    aether_runtime_text_input_state current{};
    if (!ReadDirect(engine, &current) || !current.ime_active || edit->revision != current.revision) return false;
    try {
        std::u16string replacement;
        if (!DecodeUtf8({edit->replacement_utf8, edit->replacement_utf8_bytes}, replacement) ||
            std::any_of(replacement.begin(), replacement.end(),
                        [](char16_t unit) { return unit < 0x20 || unit == 0x7f; }) ||
            !SendDirectText(engine, replacement)) return false;
        ++state_.revision;
        return true;
    } catch (...) {
        return false;
    }
}

#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_TEXT_INPUT)
bool RuntimeTextInput::Read(engine_handle_t engine, aether_runtime_text_input_state *state) {
    if (!engine || !state) return false;
    engine_text_input_state_t source{};
    source.struct_size = sizeof(source);
    if (engine_get_text_input_state(engine, &source) != ENGINE_RESULT_OK) {
        Reset();
        return false;
    }
    aether_runtime_text_input_state next{};
    next.ime_active = source.ime_active != 0;
    next.ime_mode = source.ime_mode;
    next.attention_point_valid = source.attention_point_valid != 0;
    next.attention_x = source.attention_x;
    next.attention_y = source.attention_y;

    try {
        std::string text;
        std::u16string text_utf16;
        if (next.attention_point_valid && source.text_available &&
            source.text_utf8_bytes < static_cast<uint32_t>(std::numeric_limits<int32_t>::max())) {
            text.resize(static_cast<size_t>(source.text_utf8_bytes) + 1);
            uint32_t written = 0;
            next.text_available =
                engine_copy_text_input_text(engine, text.data(), static_cast<uint32_t>(text.size()), &written) ==
                    ENGINE_RESULT_OK &&
                written == source.text_utf8_bytes;
            text.resize(next.text_available ? written : 0);
            next.text_available = next.text_available && DecodeUtf8(text, text_utf16);
            if (!next.text_available) text.clear();
        }

        auto editor = next.attention_point_valid ? krkr2_runtime::ReadFocusedTextEditor()
                                                 : krkr2_runtime::FocusedTextEditor{};
        next.can_edit = next.text_available && editor.can_edit && editor.text == text_utf16;
        if (next.can_edit) {
            next.selection_start = ClampToScalarBoundary(text_utf16, editor.anchor);
            next.selection_end = ClampToScalarBoundary(text_utf16, editor.caret);
        } else if (next.text_available) {
            next.selection_start = ScalarOffsetToUtf16(text_utf16, source.selection_start);
            next.selection_end = ScalarOffsetToUtf16(text_utf16, source.selection_end);
        }
        next.revision = state_.revision;
        if (next.revision == 0 || next.ime_active != state_.ime_active ||
            next.ime_mode != state_.ime_mode || next.attention_point_valid != state_.attention_point_valid ||
            next.text_available != state_.text_available || next.can_edit != state_.can_edit ||
            next.selection_start != state_.selection_start || next.selection_end != state_.selection_end ||
            text != text_ || editor.owner != editor_ || editor.anchor != raw_anchor_ || editor.caret != raw_caret_) {
            ++next.revision;
        }
        text_ = std::move(text);
        editor_ = std::move(editor.owner);
        raw_anchor_ = editor.anchor;
        raw_caret_ = editor.caret;
        next.text_utf8 = next.text_available ? text_.c_str() : nullptr;
        next.text_utf8_bytes = text_.size();
        *state = state_ = next;
        return true;
    } catch (...) {
        Reset();
        return false;
    }
}

bool RuntimeTextInput::Edit(engine_handle_t engine, const aether_runtime_text_edit *edit) {
    if (!edit || (!edit->replacement_utf8 && edit->replacement_utf8_bytes)) return false;
    try {
        std::u16string replacement;
        if (edit->replacement_utf8_bytes &&
            !DecodeUtf8(std::string_view(edit->replacement_utf8, edit->replacement_utf8_bytes), replacement)) return false;
        // KAG's single-line keypress path accepts printable characters.
        if (std::any_of(replacement.begin(), replacement.end(),
                        [](char16_t unit) { return unit < 0x20 || unit == 0x7f; })) return false;
        aether_runtime_text_input_state current{};
        if (!Read(engine, &current) || !current.attention_point_valid || edit->revision != current.revision ||
            !krkr2_runtime::CanApplyFocusedTextEdit()) return false;

        bool applied = false;
        if (current.can_edit) {
            const auto editor = krkr2_runtime::ReadFocusedTextEditor();
            if (editor.owner != editor_) return false;
            applied = krkr2_runtime::ApplyFocusedTextEdit(
                editor, edit->replace_start, edit->replace_end, replacement,
                edit->selection_start, edit->selection_end);
        } else if (edit->replace_start == -1 && edit->replace_end == -1 &&
                   edit->selection_start == -1 && edit->selection_end == -1) {
            applied = SendDirectText(engine, replacement);
        }
        if (applied) ++state_.revision;
        return applied;
    } catch (...) {
        return false;
    }
}
#else
bool RuntimeTextInput::Read(engine_handle_t, aether_runtime_text_input_state *) {
    return false;
}

bool RuntimeTextInput::Edit(engine_handle_t, const aether_runtime_text_edit *) {
    return false;
}
#endif

void RuntimeTextInput::Reset() {
    const auto revision = state_.revision + 1;
    state_ = {};
    state_.revision = revision;
    text_.clear();
    editor_.reset();
    raw_anchor_ = 0;
    raw_caret_ = 0;
}

} // namespace aether::native_host
