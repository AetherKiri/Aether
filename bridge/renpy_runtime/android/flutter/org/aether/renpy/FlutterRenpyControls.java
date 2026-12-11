package org.aether.renpy;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Context;
import android.content.DialogInterface;
import android.content.Intent;
import android.graphics.drawable.GradientDrawable;
import android.text.InputType;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.Window;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.List;
import java.util.function.BooleanSupplier;

/** Native controls over the SDL view in the private Flutter Ren'Py Activity. */
final class FlutterRenpyControls {
    static final String VISIBLE_EXTRA = "renpy_controls_visible";

    private final Activity activity;
    private final FrameLayout content;
    private final RenpyHost host;
    private final BooleanSupplier sessionActive;
    private final boolean chinese;
    private final int touchSlop;
    private final LinearLayout pad;
    private final Button toggle;
    private final List<KeyButton> keys = new ArrayList<>();
    private AlertDialog textDialog;

    FlutterRenpyControls(Activity activity, FrameLayout content, RenpyHost host, BooleanSupplier sessionActive) {
        this.activity = activity;
        this.content = content;
        this.host = host;
        this.sessionActive = sessionActive;
        touchSlop = ViewConfiguration.get(activity).getScaledTouchSlop();
        Intent launch = activity.getIntent();
        chinese = launch.getBooleanExtra("renpy_controls_chinese", false);
        String layout = launch.getStringExtra("renpy_controls_layout");
        float opacity = launch.getFloatExtra("renpy_controls_opacity", 1.0f);
        if (!Float.isFinite(opacity)) opacity = 1.0f;

        // Keep their hit rectangles as SDL siblings for simultaneous game and pad touches.
        content.setMotionEventSplittingEnabled(true);
        pad = new LinearLayout(activity);
        pad.setOrientation(LinearLayout.VERTICAL);
        pad.setGravity(Gravity.CENTER_HORIZONTAL);
        pad.setMotionEventSplittingEnabled(true);
        pad.setPadding(dp(4), dp(4), dp(4), dp(4));
        pad.setAlpha(Math.max(0.2f, Math.min(1.0f, opacity)));
        GradientDrawable surface = new GradientDrawable();
        surface.setColor(0xe61a1d23);
        surface.setCornerRadius(dp(12));
        pad.setBackground(surface);
        FrameLayout.LayoutParams panel = new FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        panel.bottomMargin = dp(12);
        content.addView(pad, panel);

        if (!"actions".equals(layout)) {
            LinearLayout directions = addRow();
            addKey(directions, "left", "←", label("Left", "左"));
            addKey(directions, "up", "↑", label("Up", "上"));
            addKey(directions, "down", "↓", label("Down", "下"));
            addKey(directions, "right", "→", label("Right", "右"));
        }
        LinearLayout actions = addRow();
        if (!"directions".equals(layout)) {
            addKey(actions, "space", label("Space", "空格"), label("Space", "空格"));
        }
        addKey(actions, "enter", label("Enter", "回车"), label("Enter", "回车"));
        addKey(actions, "escape", label("Esc", "退出"), label("Escape", "退出键"));
        if (!"directions".equals(layout)) {
            addKey(actions, "backspace", "⌫", label("Backspace", "退格"));
        }
        LinearLayout shortcuts = addRow();
        addKey(shortcuts, "f5", "F5", "F5");
        addKey(shortcuts, "f9", "F9", "F9");
        Button typeText = new Button(activity);
        tuneButton(typeText, label("Type text", "输入文字"), label("Type text", "输入文字"));
        typeText.setOnClickListener(view -> showTextDialog());
        shortcuts.addView(typeText);

        toggle = new Button(activity);
        tuneButton(toggle, "", "");
        toggle.setOnClickListener(view -> setPadOpen(pad.getVisibility() != View.VISIBLE));
        FrameLayout.LayoutParams entry = new FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.TOP | Gravity.END);
        entry.topMargin = dp(8);
        entry.setMarginEnd(dp(8));
        content.addView(toggle, entry);
        setPadOpen(false);
    }

    private String label(String english, String simplifiedChinese) {
        return chinese ? simplifiedChinese : english;
    }

    private int dp(int value) {
        return Math.round(value * activity.getResources().getDisplayMetrics().density);
    }

    private LinearLayout addRow() {
        LinearLayout row = new LinearLayout(activity);
        row.setGravity(Gravity.CENTER);
        row.setMotionEventSplittingEnabled(true);
        pad.addView(row, new LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        return row;
    }

    private void tuneButton(Button button, String title, String description) {
        button.setText(title);
        button.setContentDescription(description);
        button.setAllCaps(false);
        button.setMinWidth(dp(48));
        button.setMinimumWidth(dp(48));
        button.setMinHeight(dp(48));
        button.setMinimumHeight(dp(48));
        button.setPadding(dp(8), 0, dp(8), 0);
        // SDL stays the normal recipient of hardware focus and keys.
        button.setFocusable(false);
    }

    private void addKey(LinearLayout row, String key, String title, String description) {
        KeyButton button = new KeyButton(activity, key);
        tuneButton(button, title, description);
        keys.add(button);
        row.addView(button);
    }

    private void setPadOpen(boolean open) {
        if (!open) releaseKeys();
        pad.setVisibility(open ? View.VISIBLE : View.GONE);
        toggle.setText(open ? label("Hide controls", "隐藏按键") : label("Game controls", "游戏按键"));
        toggle.setContentDescription(open
            ? label("Hide game controls", "隐藏游戏按键") : label("Show game controls", "显示游戏按键"));
    }

    private boolean canUseKeys() {
        return pad.getVisibility() == View.VISIBLE && sessionActive.getAsBoolean()
            && activity.hasWindowFocus() && textDialog == null;
    }

    private void sendKey(String key, boolean pressed) {
        String text = pressed && "space".equals(key) ? ",\"text\":\" \"" : "";
        host.sendInput("{\"type\":\"key\",\"key\":\"" + key + "\",\"pressed\":" + pressed + text + "}");
    }

    void releaseKeys() {
        for (KeyButton button : keys) button.releaseKey();
    }

    boolean dismissTextDialog() {
        AlertDialog dialog = textDialog;
        if (dialog == null) return false;
        textDialog = null;
        dialog.dismiss();
        return true;
    }

    void dispose() {
        releaseKeys();
        dismissTextDialog();
        content.removeView(toggle);
        content.removeView(pad);
    }

    private void showTextDialog() {
        if (!canUseKeys()) return;
        releaseKeys();
        EditText input = new EditText(activity);
        input.setSingleLine(true);
        input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        input.setImeOptions(EditorInfo.IME_ACTION_SEND);
        input.setHint(label("Text", "文字"));
        AlertDialog dialog = new AlertDialog.Builder(activity)
            .setTitle(label("Type text", "输入文字"))
            .setView(input)
            .setNegativeButton(label("Cancel", "取消"), null)
            .setPositiveButton(label("Send", "发送"), (source, which) -> {
                if (source == textDialog && sessionActive.getAsBoolean() && input.length() != 0) {
                    host.sendInput(textEvent(input.getText().toString()));
                }
            })
            .create();
        textDialog = dialog;
        dialog.setOnDismissListener(ignored -> {
            if (textDialog == dialog) textDialog = null;
            releaseKeys();
        });
        input.setOnEditorActionListener((view, action, event) -> {
            if (action != EditorInfo.IME_ACTION_SEND) return false;
            return dialog.getButton(DialogInterface.BUTTON_POSITIVE).performClick();
        });
        Window window = dialog.getWindow();
        if (window != null) window.setSoftInputMode(
            WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
                | WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        input.requestFocus();
        dialog.show();
    }

    private static String textEvent(String text) {
        String quoted = JSONObject.quote(text);
        StringBuilder event = new StringBuilder("{\"type\":\"text\",\"text\":");
        for (int index = 0; index < quoted.length(); index++) {
            char character = quoted.charAt(index);
            if (character < 0x7f) {
                event.append(character);
            } else {
                // JNI uses modified UTF-8. ASCII JSON escapes preserve UTF-16 pairs for Python.
                event.append("\\u");
                for (int shift = 12; shift >= 0; shift -= 4) {
                    event.append(Character.forDigit((character >> shift) & 0xf, 16));
                }
            }
        }
        return event.append('}').toString();
    }

    private final class KeyButton extends Button {
        private final String key;
        private int pointer = -1;
        private boolean finishingTouch;

        KeyButton(Context context, String key) {
            super(context);
            this.key = key;
            setClickable(true);
        }

        @Override public boolean performClick() {
            super.performClick();
            if (finishingTouch) return true;
            if (pointer != -1 || !canUseKeys()) return false;
            sendKey(key, true);
            sendKey(key, false);
            return true;
        }

        @Override public boolean onTouchEvent(MotionEvent event) {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    if (!canUseKeys()) return false;
                    releaseKey();
                    pointer = event.getPointerId(0);
                    setPressed(true);
                    sendKey(key, true);
                    return true;
                case MotionEvent.ACTION_MOVE:
                    int index = event.findPointerIndex(pointer);
                    if (index >= 0 && !withinButton(event, index)) releaseKey();
                    break;
                case MotionEvent.ACTION_POINTER_UP:
                case MotionEvent.ACTION_UP:
                    int released = event.getActionIndex();
                    if (pointer == event.getPointerId(released)) {
                        boolean clicked = withinButton(event, released);
                        releaseKey();
                        if (clicked) {
                            finishingTouch = true;
                            performClick();
                            finishingTouch = false;
                        }
                    }
                    break;
                case MotionEvent.ACTION_CANCEL:
                    releaseKey();
                    break;
                default:
                    break;
            }
            return true;
        }

        private boolean withinButton(MotionEvent event, int index) {
            float x = event.getX(index);
            float y = event.getY(index);
            return x >= -touchSlop && x < getWidth() + touchSlop
                && y >= -touchSlop && y < getHeight() + touchSlop;
        }

        private void releaseKey() {
            if (pointer == -1) return;
            pointer = -1;
            setPressed(false);
            sendKey(key, false);
        }
    }
}
