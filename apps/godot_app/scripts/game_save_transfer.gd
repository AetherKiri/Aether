extends Node

signal webdav_feedback(message: String)

const WebDAV := preload("res://scripts/game_save_webdav.gd")
const Archive := preload("res://scripts/game_save_archive.gd")
const Locations := preload("res://scripts/game_save_locations.gd")
var host
var busy := false
var worker: Thread
var webdav_request: RefCounted
var operation := ""
var phase := ""
var game_name := ""
var game_engine := ""
var banks: Dictionary
var archive_path := ""
var snapshot: Dictionary

func _storage_path(relative: String) -> String:
    return ProjectSettings.globalize_path("user://".path_join(relative))

func _platform_name() -> String:
    return OS.get_name()

func _prune_exports(root: String) -> void:
    var directory := DirAccess.open(root)
    if directory == null:
        return
    var cutoff := int(Time.get_unix_time_from_system()) - 86400
    for name in directory.get_directories():
        if directory.is_link(name):
            continue
        var folder := directory.get_current_dir().path_join(name)
        var contents := DirAccess.open(folder)
        if contents == null:
            continue
        for file in contents.get_files():
            var path := folder.path_join(file)
            if not contents.is_link(file) and file.ends_with(".zip") and FileAccess.get_modified_time(path) < cutoff:
                DirAccess.remove_absolute(path)
        DirAccess.remove_absolute(folder) # Only succeeds when empty.

func _ready() -> void:
    host = get_parent()
    set_process(false)

func _text(zh: String, en: String, ja: String, es: String = "", hant: String = "") -> String:
    var shell = host.get_node_or_null("ShellInterface")
    return shell.text(zh, en, ja, zh if hant.is_empty() else hant, es) if shell != null else en

func _notice(message: String) -> void:
    var shell = host.get_node_or_null("ShellInterface")
    if shell != null and is_instance_valid(shell.view) and shell.enabled:
        shell.view.show_notice(message)
    else:
        host._show_message(message)

func _refresh() -> void:
    var shell = host.get_node_or_null("ShellInterface")
    if shell != null and is_instance_valid(shell.view) and shell.enabled and shell.view.route == "detail":
        shell.view.rebuild(true)

func recover_minori_legacy(game: Dictionary) -> void:
    if busy or host.game_running:
        return
    var path := String(game.get("path", ""))
    var engine := String(game.get("engine", ""))
    if engine.is_empty():
        engine = host._game_runtime_kind(path)
    if path.is_empty() or engine != "minori":
        return
    var result := Locations.recover_minori_legacy(host._game_runtime_root(path), OS.get_user_data_dir())
    if not String(result.error).is_empty():
        _notice(_text("无法恢复旧版存档。恢复要求游戏的本地存档目录为空：%s", "Could not recover the legacy saves. Recovery requires an empty game-local save folder: %s", "旧セーブを復元できませんでした。復元には空のゲーム内セーブフォルダーが必要です：%s", "No se pudieron recuperar las partidas antiguas. La carpeta de guardado del juego debe estar vacía: %s") % result.error)
        return
    _notice(_text("旧版存档已复制到游戏目录，原文件仍保留。", "Legacy saves were copied into the game folder. The originals were kept.", "旧セーブをゲームフォルダーにコピーしました。元のファイルは残っています。", "Se copiaron las partidas antiguas a la carpeta del juego. Se conservaron los archivos originales."))
    _refresh()

func _feedback(message: String) -> void:
    if webdav_feedback.get_connections().is_empty():
        _notice(message)
    else:
        webdav_feedback.emit(message)

func webdav_config() -> Dictionary:
    var player = host.player
    if player != null and player.has_method("native_webdav_config_read"):
        var json := String(player.native_webdav_config_read())
        if json.is_empty():
            return {}
        if json != "error":
            var config = JSON.parse_string(json)
            if config is Dictionary:
                return config
    return {"error": _error_text("webdav_storage")}

func save_webdav_config(config: Dictionary) -> bool:
    if busy:
        _feedback(_error_text("busy"))
        return false
    if not config.is_empty() and not WebDAV.valid_config(config):
        _feedback(_error_text("webdav_config"))
        return false
    var player = host.player
    # Even an unreadable credential (e.g. a lost key) must be clearable.
    var previous := {} if config.is_empty() else webdav_config()
    if previous.has("error") or player == null or not player.has_method("native_webdav_config_write") \
            or not player.native_webdav_config_write("" if config.is_empty() else JSON.stringify(config)):
        _feedback(_error_text("webdav_storage"))
        return false
    for field in ["server", "directory", "username"]:
        if config.is_empty() or previous.get(field) != config.get(field):
            var path := _storage_path("webdav_history.json")
            if FileAccess.file_exists(path):
                DirAccess.remove_absolute(path)
            break
    _feedback(_text("已清除 WebDAV 配置。", "WebDAV settings cleared.", "WebDAV 設定を削除しました。", "Ajustes de WebDAV borrados.", "已清除 WebDAV 設定。") if config.is_empty() else
        _text("已保存 WebDAV 配置。", "WebDAV settings saved.", "WebDAV 設定を保存しました。", "Ajustes de WebDAV guardados.", "已儲存 WebDAV 設定。"))
    return true

func _new_webdav_request() -> RefCounted:
    return ClassDB.instantiate("AetherWebDAVRequest") if ClassDB.class_exists("AetherWebDAVRequest") else null

func _configure_webdav(config: Dictionary) -> String:
    if not WebDAV.valid_config(config):
        return "webdav_config"
    webdav_request = _new_webdav_request()
    if webdav_request == null or not webdav_request.configure(config):
        webdav_request = null
        return "webdav_storage"
    return ""

func test_webdav(config: Dictionary) -> void:
    if busy:
        _feedback(_error_text("busy"))
        return
    var error := _configure_webdav(config)
    if not error.is_empty():
        _feedback(_error_text(error))
        return
    operation = "webdav_test"
    archive_path = ""
    busy = true
    set_process(true)
    _start_worker("webdav", WebDAV.test.bind(webdav_request))

func _webdav_history() -> Dictionary:
    var path := _storage_path("webdav_history.json")
    if FileAccess.file_exists(path):
        var data = JSON.parse_string(FileAccess.get_file_as_string(path))
        if data is Dictionary:
            return data
    return {}

func _record_webdav_result(code: String, created_at: Variant) -> void:
    # No settings or paths in this file. Failed attempts retain the last
    # verified archive's creation time, even across app restarts.
    var history := _webdav_history()
    var key := WebDAV.key(game_name, game_engine)
    var record = history.get(key)
    if not record is Dictionary:
        record = {}
    record.result = code
    if created_at is String and created_at.length() == 19 and created_at[10] == "T":
        record.created_at = created_at
    history[key] = record
    var file := FileAccess.open(_storage_path("webdav_history.json"), FileAccess.WRITE)
    if file != null:
        file.store_string(JSON.stringify(history))

func webdav_status(game: Dictionary) -> String:
    var history := _webdav_history()
    if history.is_empty():
        return ""
    var location := _location(game)
    var record = history.get(WebDAV.key(WebDAV.game_name(game), location.engine))
    if not record is Dictionary or not record.get("result") is String:
        return ""
    var result := _webdav_message(record.result)
    if record.get("created_at") is String:
        return _text("最近备份：%s UTC", "Last backup: %s UTC", "前回のバックアップ：%s UTC", "Última copia: %s UTC", "最近備份：%s UTC") % String(record.created_at).replace("T", " ") + "\n" + result
    return result

func _webdav_message(code: String) -> String:
    match code:
        "webdav_test":
            return _text("WebDAV 连接和读写测试成功。", "WebDAV connection, read and write tests passed.", "WebDAV の接続・読み書きに成功しました。", "Conexión, lectura y escritura en WebDAV correctas.", "WebDAV 連線和讀寫測試成功。")
        "webdav_upload":
            return _text("已备份到 WebDAV。", "Backed up to WebDAV.", "WebDAV にバックアップしました。", "Copia guardada en WebDAV.", "已備份至 WebDAV。")
        "webdav_download":
            return _text("已从 WebDAV 恢复存档。", "Saves restored from WebDAV.", "WebDAV から復元しました。", "Partidas restauradas desde WebDAV.", "已從 WebDAV 還原存檔。")
        "webdav_restored_with_backup":
            return _text("已从 WebDAV 恢复，并已备份原有本地存档。", "Restored from WebDAV. Previous local saves were backed up.", "WebDAV から復元し、以前のセーブをバックアップしました。", "Partidas restauradas desde WebDAV. Se guardó una copia de las partidas anteriores.", "已從 WebDAV 還原，並已備份原有本機存檔。")
        _:
            return _error_text(code)

func _location(game: Dictionary) -> Dictionary:
    var path := String(game.get("path", ""))
    return Locations.launch_location(host._game_runtime_root(path), Locations.save_engine(host, game), host._resolve_launch(game))

func _start_worker(next_phase: String, task: Callable) -> void:
    phase = next_phase
    worker = Thread.new()
    if worker.start(task) != OK:
        worker = null
        _fail("write_failed")

func _backup_path() -> String:
    return _storage_path("save_backups").path_join(Archive.folder_name(game_name)).path_join(archive_path.get_base_dir().get_file() + ".zip")

func start(action: String, game: Dictionary) -> void:
    if busy or host.game_running or host.get("game_storage_busy") == true:
        return
    if action not in ["share", "upload", "download", "webdav_upload", "webdav_download"]:
        return
    var is_webdav := action.begins_with("webdav_")
    var sync = host.get_node_or_null("GameSaveSync")
    if sync != null and (sync.busy or sync.tracking):
        return
    if action == "webdav_download" and _platform_name() == "iOS" and host._game_save_sync().enabled(game):
        return
    archive_path = ""
    snapshot = game.duplicate(true)
    game_name = WebDAV.game_name(snapshot) if is_webdav else host._game_display_title(snapshot)
    var location := _location(snapshot)
    var root := String(location.root)
    game_engine = String(location.engine)
    if is_webdav:
        if game_name.is_empty() or game_engine.is_empty():
            _notice(_error_text("different_game"))
            return
        var config := webdav_config()
        if config.has("error"):
            _notice(config.error)
            return
        var error := _configure_webdav(config)
        if not error.is_empty():
            _notice(_error_text(error))
            return
    if action == "download":
        var preparation := Locations.prepare_import(root, game_engine, snapshot, OS.get_user_data_dir())
        if preparation == "launch_required":
            _notice(_error_text("launch_required"))
            return
        if not preparation.is_empty():
            _notice(_text("无法准备游戏目录中的存档：%s", "Could not prepare saves in the game folder: %s", "ゲームフォルダー内のセーブデータを準備できませんでした：%s", "No se pudieron preparar las partidas en la carpeta del juego: %s") % preparation)
            return
    # Download must never write into a pre-migration application bank.
    banks = Locations.resolve(root, game_engine, snapshot, "", action in ["download", "webdav_download"])
    if banks.is_empty():
        webdav_request = null
        _notice(_text("无法确定此游戏的独立存档目录，未读取其他游戏的存档。", "This game's separate save folder could not be identified.", "このゲーム専用のセーブフォルダーを特定できませんでした。", "No se ha podido identificar la carpeta de partidas guardadas propia de este juego."))
        return
    operation = action
    var exports := _storage_path("save_exports")
    _prune_exports(exports)
    var folder := exports.path_join(str(Time.get_unix_time_from_system()).replace(".", "-"))
    if DirAccess.make_dir_recursive_absolute(folder) != OK:
        _fail("write_failed")
        return
    archive_path = folder.path_join(Archive.folder_name(game_name) + ".zip")
    busy = true
    set_process(true)
    _refresh()
    match action:
        "webdav_upload":
            _start_worker("webdav", WebDAV.upload.bind(webdav_request, game_name, game_engine, banks, archive_path))
        "webdav_download":
            _start_worker("webdav", WebDAV.download.bind(webdav_request, game_name, game_engine, banks, archive_path, _backup_path(), root, snapshot))
        "download":
            _native()
        _:
            _start_worker("pack", Archive.export_zip.bind(game_name, game_engine, banks, archive_path))

func _native() -> void:
    phase = "native"
    var player = host.player
    var title := _text("选择 iCloud Drive 存档文件夹", "Choose an iCloud Drive saves folder", "iCloud Drive のセーブフォルダーを選択", "Elige una carpeta de partidas guardadas de iCloud Drive")
    if operation == "share":
        title = game_name + " · " + _text("存档", "Saves", "セーブデータ", "Partidas guardadas")
    if _platform_name() not in ["macOS", "iOS", "Android"] and operation == "share":
        _save_to_file()
        return
    if player == null or not player.has_method("native_save_transfer_begin") \
        or not player.native_save_transfer_begin(operation, archive_path, Archive.folder_name(game_name), title):
        _fail("cloud_failed" if operation != "share" else "unavailable")

func _save_to_file() -> void:
    var dialog := FileDialog.new()
    dialog.access = FileDialog.ACCESS_FILESYSTEM
    dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
    dialog.use_native_dialog = true
    dialog.filters = PackedStringArray(["*.zip ; ZIP"])
    dialog.current_file = archive_path.get_file()
    dialog.file_selected.connect(func(path: String):
        var error := DirAccess.copy_absolute(archive_path, path)
        dialog.queue_free()
        if error != OK:
            _fail("write_failed")
        else:
            _finish(_text("存档已导出。", "Saves exported.", "セーブデータを書き出しました。", "Partidas guardadas exportadas."))
    )
    dialog.canceled.connect(func():
        dialog.queue_free()
        _finish("")
    )
    add_child(dialog)
    dialog.popup_centered_ratio(0.7)
    phase = "file_dialog"

func _process(_delta: float) -> void:
    if worker != null:
        if worker.is_alive():
            return
        var result: Dictionary = worker.wait_to_finish()
        worker = null
        if not result.ok:
            _fail(String(result.error))
        elif phase == "webdav":
            var code := "webdav_restored_with_backup" if not String(result.get("backup", "")).is_empty() else operation
            if operation != "webdav_test":
                _record_webdav_result(code, result.get("created_at"))
            _finish(_webdav_message(code))
        elif phase == "pack":
            _native()
        else:
            if String(result.get("backup", "")).is_empty():
                _finish(_text("当前游戏的存档已同步。", "This game's saves are synced.", "このゲームのセーブデータを同期しました。", "Las partidas guardadas de este juego están sincronizadas."))
            else:
                _finish(_text("当前游戏的存档已同步，本地旧存档已备份。", "This game's saves are synced. Previous local saves were backed up.", "このゲームのセーブデータを同期しました。以前のデータはバックアップ済みです。", "Las partidas guardadas de este juego están sincronizadas. Se ha hecho una copia de seguridad de las partidas guardadas locales anteriores."))
        return
    if phase != "native" or host.player == null:
        return
    var value := String(host.player.native_save_transfer_take_result())
    if value.is_empty():
        return
    var result = JSON.parse_string(value)
    if not result is Dictionary:
        _fail("invalid_archive")
        return
    match result.get("status", "error"):
        "downloaded":
            # The snapshot is captured before any async work; never substitute
            # whatever game happens to be selected when the download completes.
            _start_worker("restore", Archive.import_zip.bind(game_name, game_engine, banks, archive_path, _backup_path()))
        "uploaded":
            _finish(_text("已保存至 iCloud Drive，系统将继续上传。", "Saved to iCloud Drive. The system will finish uploading.", "iCloud Drive に保存しました。アップロードはシステムが続行します。", "Guardado en iCloud Drive. El sistema terminará la subida."))
        "shared", "presented", "cancelled":
            _finish("")
        "not_icloud":
            _fail("not_icloud")
        "not_found":
            _fail("not_found")
        _:
            _fail("cloud_failed" if operation != "share" else "unavailable")

func _fail(reason: String) -> void:
    if operation in ["webdav_upload", "webdav_download"]:
        _record_webdav_result(reason, null)
    _finish(_error_text(reason))

func _error_text(reason: String) -> String:
    var messages := {
        "busy": _text("请等待当前操作完成。", "Wait for the current operation to finish.", "現在の処理が終わるまでお待ちください。", "Espera a que termine la operación actual.", "請等待目前操作完成。"),
        "webdav_config": _text("请在设置的存储中填写 WebDAV HTTPS 地址、相对目录和凭据。", "Enter an HTTPS WebDAV URL, relative folder and credentials in Settings → Storage.", "設定のストレージで WebDAV の HTTPS URL、相対パス、認証情報を入力してください。", "Introduce una URL HTTPS de WebDAV, una carpeta relativa y las credenciales en Ajustes → Almacenamiento.", "請在設定的儲存空間中填寫 WebDAV HTTPS 網址、相對目錄和憑證。"),
        "webdav_storage": _text("无法访问系统安全存储，请检查权限或解锁后重试。", "Secure storage is unavailable. Check permissions or unlock it and retry.", "安全なストレージにアクセスできません。権限やロックを確認してください。", "No se puede acceder al almacén seguro. Comprueba los permisos o desbloquéalo.", "無法存取系統安全儲存空間，請檢查權限或解鎖後重試。"),
        "webdav_network": _text("WebDAV 操作未完成，请检查网络、证书和服务器目录。", "WebDAV failed. Check the connection, certificate and server folder.", "WebDAV 操作に失敗しました。接続、証明書、フォルダーを確認してください。", "Falló WebDAV. Comprueba la conexión, el certificado y la carpeta del servidor.", "WebDAV 操作未完成，請檢查網路、憑證和伺服器目錄。"),
        "webdav_auth": _text("WebDAV 拒绝访问，请检查用户名、密码和目录权限。", "WebDAV denied access. Check the username, password and folder permissions.", "WebDAV へのアクセスが拒否されました。ユーザー名、パスワード、権限を確認してください。", "WebDAV denegó el acceso. Comprueba el usuario, la contraseña y los permisos.", "WebDAV 拒絕存取，請檢查使用者名稱、密碼和目錄權限。"),
        "webdav_missing": _text("WebDAV 目录里没有找到此游戏的备份。", "No backup for this game was found in the WebDAV folder.", "WebDAV にこのゲームのバックアップがありません。", "No se encontró una copia de este juego en WebDAV.", "WebDAV 目錄裡找不到此遊戲的備份。"),
        "webdav_verify": _text("上传校验失败，已保留原有 WebDAV 备份。", "Upload verification failed. The previous WebDAV backup was kept.", "アップロードの検証に失敗しました。以前のバックアップは保持されています。", "La verificación falló. Se conservó la copia anterior en WebDAV.", "上傳驗證失敗，已保留原有 WebDAV 備份。"),
        "launch_required": _text("请先启动一次此游戏并退出，让引擎完成旧存档迁移，再同步。", "Launch and close this game once so it can migrate its old saves before syncing.", "旧セーブの移行のため、一度ゲームを起動して終了してから同期してください。", "Abre y cierra el juego una vez para migrar las partidas antiguas antes de sincronizar."),
        "no_saves": _text("当前游戏还没有可导出的存档。", "This game has no saves to export yet.", "このゲームには書き出せるセーブデータがありません。", "Este juego aún no tiene partidas guardadas que exportar."),
        "different_game": _text("存档的游戏名或引擎不匹配，未修改本地存档。", "The game name or engine does not match. Local saves were not changed.", "ゲーム名またはエンジンが一致しません。ローカルデータは変更していません。", "El nombre del juego o el motor no coinciden. No se han modificado las partidas guardadas locales."),
        "invalid_archive": _text("存档压缩包无效或已损坏，未修改本地存档。", "The save archive is invalid or damaged. Local saves were not changed.", "セーブの圧縮ファイルが無効または破損しています。", "El archivo de partidas guardadas no es válido o está dañado. No se han modificado las partidas guardadas locales."),
        "unsafe_path": _text("存档路径异常，操作已停止。", "An unsafe save path was detected. The operation was stopped.", "セーブのパスに問題があるため中止しました。", "Se ha detectado una ruta de partidas guardadas no segura. Se ha detenido la operación."),
        "too_large": _text("存档过大，无法打包。", "The save bank is too large to package.", "セーブデータが大きすぎます。", "Las partidas guardadas ocupan demasiado para empaquetarlas."),
        "not_icloud": _text("请选择 iCloud Drive 中的文件夹，两台设备需选择同一个文件夹。", "Choose a folder in iCloud Drive. Select the same folder on both devices.", "iCloud Drive 内の同じフォルダーを両方の端末で選択してください。", "Elige una carpeta de iCloud Drive. Selecciona la misma carpeta en ambos dispositivos."),
        "not_found": _text("iCloud 中没有找到当前游戏的存档，请先在另一台设备上传。", "No iCloud saves were found for this game. Upload them from your other device first.", "このゲームの iCloud セーブがありません。別の端末から先にアップロードしてください。", "No se han encontrado partidas guardadas de este juego en iCloud. Súbelas antes desde tu otro dispositivo."),
        "cloud_failed": _text("iCloud 操作未完成，请检查网络和文件夹访问权限后重试。", "iCloud could not complete the operation. Check your connection and folder access, then retry.", "iCloud 操作を完了できませんでした。通信とフォルダーへのアクセスを確認してください。", "iCloud no ha podido completar la operación. Comprueba la conexión y el acceso a la carpeta y vuelve a intentarlo."),
        "unavailable": _text("系统分享暂时无法打开，请稍后重试。", "System sharing is unavailable. Please try again.", "システムの共有を開けませんでした。", "La función de compartir del sistema no está disponible. Vuelve a intentarlo."),
        "rollback_failed": _text("存档恢复未完成，自动回滚失败。原存档备份保留在 save_backups 中，请勿继续游戏。", "Restore and rollback did not complete. The original backup is in save_backups; do not resume the game yet.", "復元とロールバックに失敗しました。元のデータは save_backups にあります。ゲームを再開しないでください。", "No se han completado la restauración ni la reversión. La copia de seguridad original está en save_backups; no reanudes el juego todavía."),
    }
    return String(messages.get(reason, _text("存档读写失败，未能完成操作。", "Could not read or write the saves.", "セーブデータを読み書きできませんでした。", "No se han podido leer ni escribir las partidas guardadas.")))

func _finish(message: String) -> void:
    busy = false
    set_process(false)
    webdav_request = null
    _refresh()
    if operation == "webdav_test":
        _feedback(message)
        return
    if not message.is_empty():
        _notice(message)
    _clean_archive()

func _clean_archive() -> void:
    # Cloud archives have no external readers. Share copies remain available
    # for receiving apps; subsequent exports prune only files older than a day.
    if not archive_path.is_empty():
        if operation != "share" and FileAccess.file_exists(archive_path):
            DirAccess.remove_absolute(archive_path)
        DirAccess.remove_absolute(archive_path.get_base_dir())

func _exit_tree() -> void:
    if worker != null and worker.is_started():
        if webdav_request != null:
            webdav_request.cancel()
        worker.wait_to_finish()
        if webdav_request != null:
            _clean_archive()
