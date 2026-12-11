#include "flutter_text_editor.h"

#include "base/EventIntf.h"
#include "environ/HostWindow.h"
#include "environ/vkdefine.h"
#include "visual/LayerIntf.h"
#include "visual/impl/DrawDevice.h"
#include "visual/impl/WindowImpl.h"

#include <algorithm>
#include <limits>

namespace aether::krkr2_runtime {
namespace {

iTJSDispatch2 *FocusedLayerOwner() {
    const auto window = TVPGetHostWindow();
    const auto device = window ? window->GetDrawDevice() : nullptr;
    const auto layer = device ? device->GetFocusedLayer() : nullptr;
    return layer && layer->GetNodeEnabled() ? layer->GetOwnerNoAddRef() : nullptr;
}

bool ReadProperty(iTJSDispatch2 *editor, const tjs_char *name, tTJSVariant &value) {
    return TJS_SUCCEEDED(editor->PropGet(TJS_IGNOREPROP, name, nullptr, &value, editor));
}

bool ReadText(iTJSDispatch2 *editor, std::u16string &text) {
    tTJSVariant value;
    if (!ReadProperty(editor, TJS_W("Edit_text"), value) || value.Type() != tvtString) return false;
    const ttstr string(value.GetString());
    if (static_cast<size_t>(string.GetLen()) > static_cast<size_t>(std::numeric_limits<int32_t>::max())) return false;
    text.assign(string.c_str(), string.GetLen());
    return true;
}

bool ReadInteger(iTJSDispatch2 *editor, const tjs_char *name, int32_t &number) {
    tTJSVariant value;
    if (!ReadProperty(editor, name, value) || value.Type() != tvtInteger) return false;
    const auto integer = value.AsInteger();
    if (integer < 0 || integer > std::numeric_limits<int32_t>::max()) return false;
    number = static_cast<int32_t>(integer);
    return true;
}

bool ReadMethod(iTJSDispatch2 *editor, const tjs_char *name, tTJSVariant &method) {
    return ReadProperty(editor, name, method) && method.Type() == tvtObject && method.AsObjectNoAddRef();
}

bool Call(iTJSDispatch2 *editor, const tTJSVariant &method) {
    return TJS_SUCCEEDED(method.AsObjectClosureNoAddRef().FuncCall(
        0, nullptr, nullptr, nullptr, 0, nullptr, editor));
}

bool SetSelection(iTJSDispatch2 *editor, int32_t anchor, int32_t caret) {
    tTJSVariant anchor_value(static_cast<tjs_int>(anchor));
    tTJSVariant caret_value(static_cast<tjs_int>(caret));
    return TJS_SUCCEEDED(editor->PropSet(TJS_IGNOREPROP, TJS_W("Edit_selAnchor"), nullptr, &anchor_value, editor)) &&
           TJS_SUCCEEDED(editor->PropSet(TJS_IGNOREPROP, TJS_W("Edit_selStart"), nullptr, &caret_value, editor));
}

bool IsScalarBoundary(std::u16string_view text, size_t offset) {
    return offset == 0 || offset == text.size() ||
           !(text[offset - 1] >= 0xd800 && text[offset - 1] <= 0xdbff &&
             text[offset] >= 0xdc00 && text[offset] <= 0xdfff);
}

bool ValidOffset(std::u16string_view text, int32_t offset) {
    return offset >= 0 && static_cast<size_t>(offset) <= text.size() &&
           IsScalarBoundary(text, static_cast<size_t>(offset));
}

void TypeReplacement(iTJSDispatch2 *editor, std::u16string_view replacement) {
    for (size_t offset = 0; offset < replacement.size();) {
        if (editor != FocusedLayerOwner()) return;
        auto *window = TVPGetHostWindow();
        const auto first = replacement[offset++];
        if (first < 0xd800 || first > 0xdbff) {
            window->OnKeyPress(first);
            continue;
        }
        // Preserve the normal window and layer script callbacks while giving
        // them the full character in one event. Splitting the surrogate pair
        // would let a script filter or length limit accept only half of it.
        tTJSVariant args[] = {ttstr(replacement.data() + offset - 1, 2), true};
        ++offset;
        static ttstr keypress(TJS_W("onKeyPress"));
        if (auto *owner = window->GetOwnerNoAddRef())
            TVPPostEvent(owner, owner, keypress, 0, TVP_EPT_IMMEDIATE, 1, args);
        if (editor == FocusedLayerOwner())
            TVPPostEvent(editor, editor, keypress, 0, TVP_EPT_IMMEDIATE, 2, args);
    }
}

} // namespace

FocusedTextEditor ReadFocusedTextEditor() {
    FocusedTextEditor result;
    auto *editor = FocusedLayerOwner();
    if (!editor) return result;

    // Keep this editor's identity unique through the host's next read, even
    // if a script replaces the focused layer and reuses a native address.
    editor->AddRef();
    result.owner = std::shared_ptr<void>(editor, [](void *object) {
        static_cast<iTJSDispatch2 *>(object)->Release();
    });
    try {
        int32_t maximum = 0;
        result.can_edit =
            editor->IsInstanceOf(0, nullptr, nullptr, TJS_W("EditLayer"), editor) == TJS_S_TRUE &&
            ReadText(editor, result.text) &&
            ReadInteger(editor, TJS_W("Edit_selAnchor"), result.anchor) &&
            ReadInteger(editor, TJS_W("Edit_selStart"), result.caret) &&
            ReadInteger(editor, TJS_W("Edit_maxChars"), maximum) &&
            static_cast<size_t>(result.anchor) <= result.text.size() &&
            static_cast<size_t>(result.caret) <= result.text.size();
        if (result.can_edit) {
            tTJSVariant method;
            result.can_edit = ReadMethod(editor, TJS_W("onKeyPress"), method) &&
                ReadMethod(editor, TJS_W("onKeyDown"), method) &&
                ReadMethod(editor, TJS_W("ensureCaretVisible"), method) &&
                ReadMethod(editor, TJS_W("showCaret"), method) &&
                ReadMethod(editor, TJS_W("update"), method);
        }
    } catch (...) {
        result.can_edit = false;
    }
    return result;
}

bool ApplyFocusedTextEdit(const FocusedTextEditor &focused, int32_t start, int32_t end,
                          std::u16string_view replacement, int32_t anchor, int32_t caret) {
    auto *editor = static_cast<iTJSDispatch2 *>(focused.owner.get());
    if (!focused.can_edit || editor != FocusedLayerOwner() || start > end ||
        !ValidOffset(focused.text, start) || !ValidOffset(focused.text, end)) return false;

    std::u16string expected = focused.text;
    expected.replace(start, end - start, replacement);
    if (!ValidOffset(expected, anchor) || !ValidOffset(expected, caret)) return false;

    int32_t maximum = 0;
    if (!ReadInteger(editor, TJS_W("Edit_maxChars"), maximum)) return false;
    if (maximum > 0 && !replacement.empty() && expected.size() > static_cast<size_t>(maximum)) {
        const auto retained = focused.text.size() - (end - start);
        if (retained >= static_cast<size_t>(maximum)) return false;
        auto accepted = static_cast<size_t>(maximum) - retained;
        if (!IsScalarBoundary(replacement, accepted)) --accepted;
        if (accepted == 0) return false;
        const auto excess = replacement.size() - accepted;
        const auto cut = static_cast<size_t>(start) + accepted;
        expected.erase(cut, excess);
        const auto adjust = [cut, excess](int32_t position) {
            const auto offset = static_cast<size_t>(position);
            if (offset <= cut) return position;
            return static_cast<int32_t>(offset - std::min(excess, offset - cut));
        };
        anchor = adjust(anchor);
        caret = adjust(caret);
        replacement = replacement.substr(0, accepted);
    }

    tTJSVariant ensure_caret, show_caret, update;
    if (!ReadMethod(editor, TJS_W("ensureCaretVisible"), ensure_caret) ||
        !ReadMethod(editor, TJS_W("showCaret"), show_caret) ||
        !ReadMethod(editor, TJS_W("update"), update)) return false;
    const auto show_selection = [&](int32_t next_anchor, int32_t next_caret) {
        return SetSelection(editor, next_anchor, next_caret) && Call(editor, ensure_caret) &&
               Call(editor, show_caret) && Call(editor, update);
    };
    if (start != end || !replacement.empty()) {
        if (!SetSelection(editor, start, end)) return false;
        if (replacement.empty()) {
            auto *window = TVPGetHostWindow();
            const auto key = focused.caret == end ? VK_BACK : VK_DELETE;
            window->OnKeyDown(key, 0);
            if (window == TVPGetHostWindow()) window->OnKeyUp(key, 0);
        } else {
            TypeReplacement(editor, replacement);
        }

        std::u16string actual;
        if (editor != FocusedLayerOwner() || !ReadText(editor, actual)) return true;
        if (actual != expected) {
            // Leave a script's changes in place. If it declined the edit,
            // remove the temporary selection used to dispatch the command.
            int32_t actual_anchor = 0, actual_caret = 0;
            if (actual == focused.text &&
                ReadInteger(editor, TJS_W("Edit_selAnchor"), actual_anchor) && actual_anchor == start &&
                ReadInteger(editor, TJS_W("Edit_selStart"), actual_caret) && actual_caret == end) {
                show_selection(focused.anchor, focused.caret);
                return false;
            }
            return true;
        }
    }
    return show_selection(anchor, caret);
}

} // namespace aether::krkr2_runtime
