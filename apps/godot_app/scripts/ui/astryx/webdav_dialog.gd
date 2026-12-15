extends "res://scripts/ui/astryx/astryx_scroll.gd"
## Keep credentials out of the shell settings draft and its normal persistence.

var shell
var transfer
var saved: Dictionary
var dialog: Control
var body: VBoxContainer
var server: LineEdit
var directory: LineEdit
var username: LineEdit
var password: LineEdit
var message: Label
var test: Button
var save: Button
var forget: Button
var keyboard_height := 0

func open(view, service, config: Dictionary) -> void:
    shell = view
    transfer = service
    saved = config
    var stack: VBoxContainer = shell._dialog("WebDAV", "")
    dialog = shell.host.active_modal_dialog
    horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
    follow_focus = true
    stack.add_child(self)
    body = shell._vbox(12)
    add_child(body)
    server = _input_field("Server", shell._text("服务器地址", "Server URL", "サーバー URL", "伺服器網址", "URL del servidor"), saved.get("server", ""))
    server.placeholder_text = "https://example.com/dav/"
    server.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_URL
    directory = _input_field("Directory", shell._text("备份目录（相对路径）", "Backup folder (relative path)", "バックアップ先（相対パス）", "備份目錄（相對路徑）", "Carpeta de copias (ruta relativa)"), saved.get("directory", "Aether/Saves"))
    username = _input_field("Username", shell._text("用户名", "Username", "ユーザー名", "使用者名稱", "Usuario"), saved.get("username", ""))
    password = _input_field("Password", shell._text("密码", "Password", "パスワード", "密碼", "Contraseña"), "")
    password.secret = true
    password.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
    server.text_changed.connect(_target_changed)
    username.text_changed.connect(_target_changed)
    _target_changed()

    body.add_child(shell._label(shell._text("测试时会按需创建备份目录，并读写一个临时文件。", "Testing creates the folder if needed and reads and writes a temporary file.", "テストでは必要に応じてフォルダーを作成し、一時ファイルを読み書きします。", "測試時會視需要建立備份目錄，並讀寫一個暫存檔。", "La prueba crea la carpeta si hace falta y lee y escribe un archivo temporal."), 13, true))
    test = shell._button(shell._text("测试连接", "Test connection", "接続テスト", "測試連線", "Probar conexión"), _submit.bind("test"), "secondary", "AstryxWebDAVTest")
    test.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    body.add_child(test)
    message = shell._label("", 14, true)
    message.name = "AstryxWebDAVFeedback"
    message.accessibility_live = AccessibilityServer.LIVE_POLITE
    message.hide()
    body.add_child(message)
    var actions: HBoxContainer = shell._hbox(8)
    body.add_child(actions)
    var cancel: Button = shell._button(shell._t("dialog.cancel"), shell.host._dismiss_modal, "quiet", "AstryxWebDAVCancel")
    save = shell._button(shell._text("保存", "Save", "保存", "儲存", "Guardar"), _submit.bind("save"), "primary", "AstryxWebDAVSave")
    for button in [cancel, save]:
        button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        actions.add_child(button)
    forget = shell._button(shell._text("清除此设备上的配置", "Clear settings on this device", "この端末の設定を削除", "清除此裝置上的設定", "Borrar ajustes de este dispositivo"), _submit.bind("forget"), "quiet", "AstryxWebDAVForget")
    forget.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    forget.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    forget.visible = not saved.is_empty()
    body.add_child(forget)
    transfer.webdav_feedback.connect(_feedback)
    if saved.has("error"):
        _feedback(saved.error)
    # Back/Escape hides the modal layer without freeing its children.
    visibility_changed.connect(_release)
    body.minimum_size_changed.connect(_layout.call_deferred)
    get_viewport().size_changed.connect(_layout)
    _layout()
    set_process(shell.host._is_touch_platform())

func _input_field(id: String, caption: String, value: String) -> LineEdit:
    var field: VBoxContainer = shell._vbox(4)
    body.add_child(field)
    field.add_child(shell._label(caption, 14, false, true))
    var edit := LineEdit.new()
    edit.name = "AstryxWebDAV" + id
    edit.accessibility_name = caption
    edit.custom_minimum_size.y = 44
    edit.text = value
    field.add_child(edit)
    edit.text_changed.connect(func(_value): message.hide())
    return edit

func _same_account() -> bool:
    return saved.get("has_password", false) and server.text == saved.server and username.text == saved.username

func _target_changed(_value: String = "") -> void:
    # Never prefill the editor or offer an old password to a different server.
    password.clear()
    password.placeholder_text = shell._text("已保存", "Saved", "保存済み", "已儲存", "Guardada") if _same_account() else ""

func _submit(action: String) -> void:
    var config := {}
    if action != "forget":
        if password.text.is_empty() and not _same_account():
            _feedback(shell._text("请输入密码。", "Enter a password.", "パスワードを入力してください。", "請輸入密碼。", "Escribe una contraseña."))
            return
        config = {"server": server.text.strip_edges(), "directory": directory.text.strip_edges(),
            "username": username.text, "password": password.text, "has_password": _same_account()}
    if action == "test":
        _feedback(shell._text("正在测试连接…", "Testing connection…", "接続テスト中…", "正在測試連線…", "Probando conexión…"), true)
        transfer.test_webdav(config)
    elif transfer.save_webdav_config(config):
        shell.host._dismiss_modal(shell.show_notice.bind(message.text))

func _feedback(text: String, busy: bool = false) -> void:
    for edit in [server, directory, username, password]:
        edit.editable = not busy
    for button in [test, save, forget]:
        button.disabled = busy
    message.text = text
    message.show()
    ensure_control_visible.call_deferred(message)

func _release() -> void:
    if not is_visible_in_tree():
        saved = {}
        password.clear()
        queue_free()

func _process(_delta: float) -> void:
    var current := DisplayServer.virtual_keyboard_get_height()
    if current != keyboard_height:
        keyboard_height = current
        _layout()

func _layout() -> void:
    if not is_visible_in_tree():
        return
    var center := dialog.get_parent() as CenterContainer
    var viewport := get_viewport_rect().size
    var safe: Rect2 = shell.host._ui_safe_rect(viewport)
    if keyboard_height > 0:
        var keyboard_top := viewport.y * (1.0 - float(keyboard_height) / maxf(1, DisplayServer.window_get_size().y))
        safe.end.y = minf(safe.end.y, keyboard_top)
        var focused := get_viewport().gui_get_focus_owner()
        if focused != null and is_ancestor_of(focused):
            ensure_control_visible.call_deferred(focused)
    center.offset_top = safe.position.y
    center.offset_bottom = safe.end.y - viewport.y
    dialog.custom_minimum_size.x = minf(460, safe.size.x - 32)
    var chrome := dialog.get_combined_minimum_size().y - custom_minimum_size.y
    custom_minimum_size.y = minf(body.get_combined_minimum_size().y, maxf(44, safe.size.y - chrome - 32))
