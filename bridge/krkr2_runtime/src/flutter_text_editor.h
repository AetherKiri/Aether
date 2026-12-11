#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <string_view>

namespace aether::krkr2_runtime {

struct FocusedTextEditor {
    std::shared_ptr<void> owner;
    std::u16string text;
    int32_t anchor = 0;
    int32_t caret = 0;
    bool can_edit = false;
};

[[gnu::visibility("hidden")]] FocusedTextEditor ReadFocusedTextEditor();
[[gnu::visibility("hidden")]] bool CanApplyFocusedTextEdit();
[[gnu::visibility("hidden")]] bool ApplyFocusedTextEdit(
    const FocusedTextEditor &editor, int32_t start, int32_t end,
    std::u16string_view replacement, int32_t anchor, int32_t caret);

} // namespace aether::krkr2_runtime
