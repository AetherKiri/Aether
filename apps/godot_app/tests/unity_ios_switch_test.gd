extends SceneTree

const Switch = preload("res://scripts/unity_ios_switch.gd")
var passed := false


func _resolve(game: Dictionary) -> Dictionary:
    return {"player": "unity", "root": game.path, "entry": "Game_Data"}


func _write(path: String, text: String) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    assert(file != null)
    file.store_string(text)
    file.close()


func _initialize() -> void:
    # An assertion aborts the test function before it can call quit().
    _run()
    quit(0 if passed else 1)


func _run() -> void:
    var folder := DirAccess.create_temp("aether-switch")
    var base := folder.get_current_dir()
    var file := base.path_join("pending")
    var home := base.path_join("Documents")
    var games := []
    for subdir in ["A", "B", "C"]:
        var root := home.path_join("Games/" + subdir + "/Same Name")
        var data := root.path_join("Game_Data")
        assert(DirAccess.make_dir_recursive_absolute(data.path_join("Managed")) == OK)
        _write(data.path_join("Managed/Assembly-CSharp.dll"), "fixture")
        _write(data.path_join("globalgamemanagers"), "fixture")
        games.append({"name": "Same Name", "path": root})
    for game in games:
        assert(Switch.queue(file, home, game, game.path.path_join("Game_Data")) == OK)
        assert(not FileAccess.get_file_as_string(file).contains("Same Name"))
        assert(Switch.take(file, home, games, _resolve) == game)
        assert(Switch.take(file, home, games, _resolve).is_empty())

    var chosen: Dictionary = games[1]
    var data: String = chosen.path.path_join("Game_Data")
    assert(Switch.queue(file, home, chosen, data) == OK)
    Switch.cancel(file)
    assert(Switch.take(file, home, games, _resolve).is_empty())
    assert(Switch.queue(file, home, chosen, data) == OK)
    assert(Switch.take(file, home, [games[0], games[2]], _resolve).is_empty())
    assert(not FileAccess.file_exists(file))
    assert(Switch.queue(file, home, chosen, data) == OK)
    assert(Switch.take(file, home, games, func(_game): return _resolve(games[2])).is_empty())
    assert(Switch.queue(file, home, chosen, data) == OK)
    assert(Switch.take(file, home, games, func(_game): return {"player": "runtime"}).is_empty())
    _write(file, "truncated")
    assert(Switch.take(file, home, games, _resolve).is_empty())
    assert(not FileAccess.file_exists(file))

    # A packed IL2CPP game must survive a process restart, including when
    # another entry of the same name is still running with the Mono backend.
    var packed: String = games[2].path.path_join("Game_Data")
    var metadata := packed.path_join("il2cpp_data/Metadata/global-metadata.dat")
    assert(DirAccess.make_dir_recursive_absolute(metadata.get_base_dir()) == OK)
    assert(DirAccess.remove_absolute(packed.path_join("globalgamemanagers")) == OK)
    _write(packed.path_join("data.unity3d"), "fixture")
    _write(metadata, "fixture")
    assert(Switch.queue(file, home, games[2], packed) == OK)
    assert(Switch.take(file, home, games, _resolve) == games[2])
    assert(Switch.take(file, home, games, _resolve).is_empty())
    assert(Switch.queue(file, home, games[2], packed) == OK)
    assert(DirAccess.remove_absolute(metadata) == OK)
    assert(Switch.take(file, home, games, _resolve).is_empty())

    # Rebase only the container UUID, never fall back to a similarly named game.
    assert(Switch.queue(file, home, chosen, data) == OK)
    var moved := base.path_join("Updated")
    assert(DirAccess.rename_absolute(home, moved) == OK)
    for game in games:
        game.path = game.path.replace(home, moved)
    assert(Switch.take(file, moved, games, _resolve) == chosen)
    print("Unity iOS switch tests passed")
    passed = true
