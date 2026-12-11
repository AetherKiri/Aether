extends Node

const Archive := preload("res://scripts/game_save_archive.gd")
const Locations := preload("res://scripts/game_save_locations.gd")
const TextConfig := preload("res://scripts/game_text_config.gd")
const TEXT_EXPORT_NAME := "Aether Game Text.json"
var host
var busy := false
var worker: Thread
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

func _prune_exports(root: String, extension: String = "zip") -> void:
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
            if not contents.is_link(file) and file.get_extension() == extension and FileAccess.get_modified_time(path) < cutoff:
                DirAccess.remove_absolute(path)
        DirAccess.remove_absolute(folder) # Only succeeds when empty.

func _ready() -> void:
    host = get_parent()
    set_process(false)

func _text(zh: String, en: String, ja: String, es: String = "", zh_hant: String = "") -> String:
    if not es.is_empty() and str(host.get("active_language")) == "es":
        return es
    var shell = host.get_node_or_null("ShellInterface")
    return shell.text(zh, en, ja, zh if zh_hant.is_empty() else zh_hant, es) if shell != null else en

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

func legacy_text_export_label() -> String:
    return _text("导出旧版文本编码", "Export legacy text encoding", "旧版の文字コードを書き出す",
        "Exportar codificación de texto antigua", "匯出舊版文字編碼")

func export_legacy_text(game: Dictionary, runtime: String) -> void:
    if busy or host.game_running:
        return
    var root: String = host._game_runtime_root(String(game.get("path", "")))
    var loaded := TextConfig.read(root, runtime, game)
    var document := TextConfig.legacy_export_document(loaded, game, runtime)
    if document.is_empty():
        _notice(_text("没有可导出的旧版文本编码。", "No legacy text encoding is available to export.", "書き出せる旧版の文字コードがありません。",
            "No hay una codificación de texto antigua para exportar.", "沒有可匯出的舊版文字編碼。"))
        return
    operation = "text_export"
    archive_path = ""
    busy = true
    _refresh()
    match _platform_name():
        "Android":
            var backup = host._media_records_backup()
            var status: String = await backup.save_json(JSON.stringify(document) + "\n", TEXT_EXPORT_NAME)
            _finish_text_export(status)
        "iOS":
            _share_legacy_text(document)
        _:
            _save_legacy_text_to_file(document)

func _share_legacy_text(document: Dictionary) -> void:
    var exports := _storage_path("game_text_exports")
    _prune_exports(exports, "json")
    var folder := exports.path_join("%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
    if DirAccess.make_dir_recursive_absolute(folder) != OK:
        _finish_text_export("error")
        return
    archive_path = folder.path_join(TEXT_EXPORT_NAME)
    var player = host.player
    if TextConfig.Config.write_document(archive_path, document, true) != OK or player == null or \
            not player.has_method("native_save_transfer_begin") or \
            not player.native_save_transfer_begin("share", archive_path, "game-text", legacy_text_export_label()):
        _finish_text_export("error")
        return
    phase = "text_share"
    set_process(true)

func _save_legacy_text_to_file(document: Dictionary) -> void:
    var dialog: FileDialog = host._create_file_dialog(legacy_text_export_label(), FileDialog.FILE_MODE_SAVE_FILE,
        PackedStringArray(["*.json ; JSON"]))
    dialog.current_file = TEXT_EXPORT_NAME
    dialog.file_selected.connect(func(path: String):
        # A native picker can authorize the selected file independently of its siblings.
        var directory := DirAccess.open(path.get_base_dir())
        if path.get_file().nocasecmp_to(TextConfig.Config.FILE_NAME) == 0 or \
                (directory != null and directory.is_link(path.get_file())):
            _finish_text_export("error")
            return
        var file := FileAccess.open(path, FileAccess.WRITE)
        if file == null:
            _finish_text_export("error")
            return
        file.store_string(JSON.stringify(document) + "\n")
        file.flush()
        var error := file.get_error()
        file.close()
        _finish_text_export("saved" if error == OK else "error")
    )
    dialog.canceled.connect(func(): _finish_text_export("cancelled"))
    host.add_child(dialog)
    dialog.popup_centered_ratio(0.7)

func _finish_text_export(status: String) -> void:
    match status:
        "saved", "shared":
            _finish(_text("已导出旧版文本编码。", "Legacy text encoding exported.", "旧版の文字コードを書き出しました。",
                "Se ha exportado la codificación de texto antigua.", "已匯出舊版文字編碼。"), true)
        "cancelled":
            _finish("")
        _:
            _finish(_text("无法导出旧版文本编码。", "Could not export the legacy text encoding.", "旧版の文字コードを書き出せませんでした。",
                "No se ha podido exportar la codificación de texto antigua.", "無法匯出舊版文字編碼。"))

func start(action: String, game: Dictionary) -> void:
    if busy or host.game_running:
        return
    if action not in ["share", "upload", "download"]:
        return
    archive_path = ""
    snapshot = game.duplicate(true)
    game_name = host._game_display_title(snapshot)
    var path := String(snapshot.get("path", ""))
    var location := Locations.launch_location(host._game_runtime_root(path), Locations.save_engine(host, snapshot), host._resolve_launch(snapshot))
    var root := String(location.root)
    game_engine = String(location.engine)
    if action == "download":
        var preparation := Locations.prepare_import(root, game_engine, snapshot, OS.get_user_data_dir())
        if preparation == "launch_required":
            _notice(_text("请先启动一次此游戏并退出，让引擎完成旧存档迁移，再同步。", "Launch and close this game once so it can migrate its old saves before syncing.", "旧セーブの移行のため、一度ゲームを起動して終了してから同期してください。", "Abre y cierra el juego una vez para migrar las partidas antiguas antes de sincronizar."))
            return
        if not preparation.is_empty():
            _notice(_text("无法准备游戏目录中的存档：%s", "Could not prepare saves in the game folder: %s", "ゲームフォルダー内のセーブデータを準備できませんでした：%s", "No se pudieron preparar las partidas en la carpeta del juego: %s") % preparation)
            return
    # Download must never write into a pre-migration application bank.
    banks = Locations.resolve(root, game_engine, snapshot, "", action == "download")
    if banks.is_empty():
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
    if action == "download":
        _native()
    else:
        phase = "pack"
        worker = Thread.new()
        if worker.start(Archive.export_zip.bind(game_name, game_engine, banks, archive_path)) != OK:
            worker = null
            _fail("write_failed")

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
        elif phase == "pack":
            _native()
        else:
            if String(result.get("backup", "")).is_empty():
                _finish(_text("当前游戏的存档已同步。", "This game's saves are synced.", "このゲームのセーブデータを同期しました。", "Las partidas guardadas de este juego están sincronizadas."))
            else:
                _finish(_text("当前游戏的存档已同步，本地旧存档已备份。", "This game's saves are synced. Previous local saves were backed up.", "このゲームのセーブデータを同期しました。以前のデータはバックアップ済みです。", "Las partidas guardadas de este juego están sincronizadas. Se ha hecho una copia de seguridad de las partidas guardadas locales anteriores."))
        return
    if phase not in ["native", "text_share"] or host.player == null:
        return
    var value := String(host.player.native_save_transfer_take_result())
    if value.is_empty():
        return
    var result = JSON.parse_string(value)
    if phase == "text_share":
        _finish_text_export(String(result.get("status", "error")) if result is Dictionary else "error")
        return
    if not result is Dictionary:
        _fail("invalid_archive")
        return
    match result.get("status", "error"):
        "downloaded":
            # The snapshot is captured before any async work; never substitute
            # whatever game happens to be selected when the download completes.
            phase = "restore"
            var backup := _storage_path("save_backups").path_join(Archive.folder_name(game_name)).path_join(archive_path.get_base_dir().get_file() + ".zip")
            worker = Thread.new()
            if worker.start(Archive.import_zip.bind(game_name, game_engine, banks, archive_path, backup)) != OK:
                worker = null
                _fail("write_failed")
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
    var messages := {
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
    _finish(String(messages.get(reason, _text("存档读写失败，未能完成操作。", "Could not read or write the saves.", "セーブデータを読み書きできませんでした。", "No se han podido leer ni escribir las partidas guardadas."))))

func _finish(message: String, keep_shared_file: bool = false) -> void:
    busy = false
    set_process(false)
    _refresh()
    if not message.is_empty():
        _notice(message)
    # Cloud archives have no external readers. Share copies remain available
    # for receiving apps; subsequent exports prune only files older than a day.
    if not archive_path.is_empty():
        if operation != "share" and not keep_shared_file and FileAccess.file_exists(archive_path):
            DirAccess.remove_absolute(archive_path)
        DirAccess.remove_absolute(archive_path.get_base_dir())

func _exit_tree() -> void:
    if worker != null and worker.is_started():
        worker.wait_to_finish()
