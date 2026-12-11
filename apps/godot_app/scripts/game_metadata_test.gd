extends SceneTree

const GameMetadata = preload("res://scripts/game_metadata.gd")

var failures := 0
var fixture_root := ""


func _init() -> void:
    fixture_root = ProjectSettings.globalize_path(
        "user://game_metadata_test_%d" % Time.get_ticks_usec()
    )
    DirAccess.make_dir_recursive_absolute(fixture_root)

    var godot_root := fixture_root.path_join("Godot Game")
    DirAccess.make_dir_absolute(godot_root)
    _write(godot_root.path_join("audio.pck"), "AKPK".repeat(25))
    _write(godot_root.path_join("truncated.pck"), "GDPC")
    _expect_equal(GameMetadata.godot_pack_file(godot_root), "", "unrelated and truncated PCK")
    _write(godot_root.path_join("00-DLC.pck"), "GDPC" + "x".repeat(96))
    _write(godot_root.path_join("Godot Game.PCK"), "GDPC" + "x".repeat(96))
    _expect_equal(GameMetadata.inspect(godot_root).engine, "godot", "Godot folder detection")
    _expect_equal(GameMetadata.godot_pack_file(godot_root), "Godot Game.PCK", "prefer game over DLC")
    _expect_equal(GameMetadata.godot_pack_file(godot_root, "00-DLC.pck"), "00-DLC.pck", "explicit pack choice")
    var pack_inbox := fixture_root.path_join("Downloads")
    DirAccess.make_dir_absolute(pack_inbox)
    var loose_pack := pack_inbox.path_join("Standalone Title.pck")
    _write(loose_pack, "GDPC" + "x".repeat(96))
    _expect_equal(GameMetadata.inspect(loose_pack).title, "Standalone Title", "standalone pack title")

    var cmvs_root := fixture_root.path_join("cmvs")
    DirAccess.make_dir_recursive_absolute(cmvs_root.path_join("data/pack"))
    _write(cmvs_root.path_join("cmvs32_CHS.exe"), "launcher")
    _write(cmvs_root.path_join("data/pack/start.ps3"), "PS2A fixture")
    _write(cmvs_root.path_join("data/pack/script.cpz"), "CPZ6 fixture")
    var cmvs := GameMetadata.inspect(cmvs_root)
    _expect_equal(String(cmvs.engine), "cmvs", "CMVS container detection")
    _expect_equal(String(cmvs.launchFile), "", "CMVS keeps directory launch")
    _write(cmvs_root.path_join("data/pack/start.pss"), "PSS0 fixture")
    var mixed := GameMetadata.inspect(cmvs_root)
    _expect_true(Array(mixed.signals).has("cmvs-ps2a-cpz"), "CMVS keeps legacy PS2A precedence")
    DirAccess.remove_absolute(cmvs_root.path_join("data/pack/start.ps3"))
    var cvns := GameMetadata.inspect(cmvs_root)
    _expect_equal(String(cvns.engine), "cmvs", "CVNS PSS0 container detection")
    _expect_equal(String(cvns.launchFile), "", "CVNS keeps directory launch")
    _expect_true(Array(cvns.signals).has("cmvs-pss0-cpz"), "CVNS structural signal")
    _write(cmvs_root.path_join("data/pack/start.pss"), "PS2A outside its expected path")
    _expect_true(not GameMetadata.is_cmvs_directory(cmvs_root), "CVNS requires PSS0 in start.pss")
    _write(cmvs_root.path_join("data/pack/start.pss"), "PSS0 fixture")
    _write(cmvs_root.path_join("data/pack/script.cpz"), "wrong magic")
    _expect_true(not GameMetadata.is_cmvs_directory(cmvs_root), "CMVS requires container magic")

    var artemis_root := fixture_root.path_join("mobile_artemis")
    DirAccess.make_dir_recursive_absolute(artemis_root)
    _write(artemis_root.path_join("launcher.exe"), "launcher")
    _write(artemis_root.path_join("root.pfs"), "pf fixture")
    _write(
        artemis_root.path_join("system.ini"),
        "[ANDROID]\nWIDTH = 1024\nHEIGHT = 768\nboot = system/first.iet\n"
    )
    var artemis := GameMetadata.inspect(artemis_root)
    _expect_equal(String(artemis.engine), "artemis", "PFS plus IET detection")
    _expect_equal(String(artemis.launchFile), "", "Artemis ignores Windows launcher")
    _expect_true(
        Array(artemis.signals).has("artemis-pfs-boot"),
        "structural Artemis signal"
    )

    var archived_artemis_root := fixture_root.path_join("archived_artemis")
    DirAccess.make_dir_recursive_absolute(archived_artemis_root)
    _write(archived_artemis_root.path_join("root.pfs"), "pf fixture")
    var archived_artemis := GameMetadata.inspect(archived_artemis_root)
    _expect_equal(String(archived_artemis.engine), "artemis", "archived Artemis detection")
    _expect_true(
        Array(archived_artemis.signals).has("artemis-pfs-archive"),
        "archived Artemis signal"
    )

    var catsystem2_root := fixture_root.path_join("amakano2plus")
    DirAccess.make_dir_recursive_absolute(catsystem2_root)
    _write(catsystem2_root.path_join("cs2.exe"), "launcher")
    _write(catsystem2_root.path_join("cs2confx.dll"), "config")
    _write(catsystem2_root.path_join("boot.dfn"), "boot cs2.exe")
    _write(catsystem2_root.path_join("kcs.int"), "packed script")
    var catsystem2 := GameMetadata.inspect(catsystem2_root)
    _expect_equal(String(catsystem2.engine), "catsystem2", "CatSystem2 marker detection")
    _expect_equal(String(catsystem2.launchFile), "", "CatSystem2 keeps directory launch")
    _expect_true(
        Array(catsystem2.signals).has("catsystem2-marker"),
        "CatSystem2 signal"
    )

    var kirikiri_root := fixture_root.path_join("kirikiri")
    DirAccess.make_dir_recursive_absolute(kirikiri_root)
    _write(kirikiri_root.path_join("game.exe"), "launcher")
    _write(kirikiri_root.path_join("data.xp3"), "archive")
    _write(kirikiri_root.path_join("system.ini"), "[Game]\nBOOT = startup.tjs\n")
    var kirikiri := GameMetadata.inspect(kirikiri_root)
    _expect_equal(String(kirikiri.engine), "kirikiri", "KiriKiri remains default")
    _expect_equal(String(kirikiri.launchFile), "data.xp3", "KiriKiri archive preferred")

    for script_path in ["startup.tjs", "data/startup.tjs", "data/STARTUP.TJS"]:
        var loose_root := fixture_root.path_join("loose_" + script_path.replace("/", "_"))
        DirAccess.make_dir_recursive_absolute(loose_root.path_join("data"))
        _write(loose_root.path_join("game.exe"), "launcher")
        _write(loose_root.path_join("data2.xp3"), "images")
        _write(loose_root.path_join("data6.xp3"), "audio")
        _write(loose_root.path_join(script_path), "// authored startup fixture")
        var loose := GameMetadata.inspect(loose_root)
        _expect_equal(String(loose.engine), "kirikiri", "loose KiriKiri detection")
        _expect_equal(String(loose.launchFile), "", "loose startup keeps the game root: " + script_path)

    var mages_root := fixture_root.path_join("MemoriesoffIF")
    DirAccess.make_dir_recursive_absolute(mages_root)
    _write(mages_root.path_join("launcher.exe"), "launcher")
    _write(mages_root.path_join("script.mpk"), "script")
    _write(mages_root.path_join("system.mpk"), "system")
    _write(mages_root.path_join("bg1.mpk"), "background")
    var mages := GameMetadata.inspect(mages_root)
    _expect_equal(String(mages.engine), "mages", "MAGES MPK detection")
    _expect_equal(String(mages.launchFile), "", "MAGES keeps directory launch")
    _expect_true(
        Array(mages.signals).has("mages-mpk-marker"),
        "MAGES structural signal"
    )

    var exe_only_root := fixture_root.path_join("kirikiri_exe_only")
    DirAccess.make_dir_recursive_absolute(exe_only_root)
    _write(exe_only_root.path_join("game.exe"), "launcher")
    var exe_only := GameMetadata.inspect(exe_only_root)
    _expect_equal(String(exe_only.launchFile), "game.exe", "KiriKiri executable fallback")

    var compiled_yuris_root := fixture_root.path_join("compiled_yuris")
    DirAccess.make_dir_recursive_absolute(compiled_yuris_root.path_join("ysbin"))
    _write(compiled_yuris_root.path_join("retail_chs.exe"), "launcher")
    _write(compiled_yuris_root.path_join("ysbin/yscfg.ybn"), "YSCF" + "0".repeat(12))
    var compiled_yuris := GameMetadata.inspect(compiled_yuris_root)
    _expect_equal(String(compiled_yuris.engine), "yuris", "retail YSCF detection")
    _expect_equal(String(compiled_yuris.launchFile), "", "retail YU-RIS directory launch")
    _expect_equal(
        String(GameMetadata.inspect(compiled_yuris_root.path_join("retail_chs.exe")).engine),
        "yuris", "retail YU-RIS explicit executable"
    )
    var packed_yuris_root := fixture_root.path_join("packed_yuris")
    DirAccess.make_dir_recursive_absolute(packed_yuris_root)
    var ypf_fixture := FileAccess.open(packed_yuris_root.path_join("ysbin.ypf"), FileAccess.WRITE)
    ypf_fixture.store_buffer(PackedByteArray([89, 80, 70, 0]))
    ypf_fixture.store_buffer("0".repeat(28).to_ascii_buffer())
    ypf_fixture.close()
    _expect_equal(String(GameMetadata.inspect(packed_yuris_root).engine), "yuris", "YPF signature detection")
    var nested_yuris_root := fixture_root.path_join("nested_yuris")
    DirAccess.make_dir_recursive_absolute(nested_yuris_root.path_join("pac"))
    _write(nested_yuris_root.path_join("renamed_launcher.exe"), "launcher")
    var nested_ypf := FileAccess.open(nested_yuris_root.path_join("pac/ysbin.ypf"), FileAccess.WRITE)
    nested_ypf.store_buffer(PackedByteArray([89, 80, 70, 0]))
    nested_ypf.store_buffer("0".repeat(28).to_ascii_buffer())
    nested_ypf.close()
    _expect_equal(String(GameMetadata.inspect(nested_yuris_root).engine), "yuris", "native pac YPF detection")
    _expect_equal(
        String(GameMetadata.inspect(nested_yuris_root.path_join("renamed_launcher.exe")).engine),
        "yuris", "native pac explicit executable detection"
    )
    _expect_equal(String(GameMetadata.inspect(fixture_root).engine), "kirikiri", "sibling packs are not adopted")
    _write(nested_yuris_root.path_join("pac/ysbin.ypf"), "not YPF" + "0".repeat(32))
    _expect_equal(String(GameMetadata.inspect(nested_yuris_root).engine), "kirikiri", "native pac still requires signature")
    _write(packed_yuris_root.path_join("ysbin.ypf"), "unrelated file" + "0".repeat(32))
    _expect_equal(String(GameMetadata.inspect(packed_yuris_root).engine), "kirikiri", "YPF extension alone is insufficient")
    _write(compiled_yuris_root.path_join("ysbin/yscfg.ybn"), "YSCF")
    _expect_equal(String(GameMetadata.inspect(compiled_yuris_root).engine), "kirikiri", "truncated YSCF rejected")

    for marker in ["Gameexe.ini", "Gameexe.dat", "Scene.pck"]:
        var siglus_root := fixture_root.path_join("siglus_" + marker.replace(".", "_"))
        DirAccess.make_dir_recursive_absolute(siglus_root)
        _write(siglus_root.path_join(marker), "siglus fixture")
        var siglus := GameMetadata.inspect(siglus_root)
        _expect_equal(String(siglus.engine), "siglus", "Siglus marker %s" % marker)

    var rfvp_root := fixture_root.path_join("rfvp")
    DirAccess.make_dir_recursive_absolute(rfvp_root)
    _expect_equal(String(GameMetadata.inspect(rfvp_root).engine), "kirikiri", "empty directory")
    _write(rfvp_root.path_join("0.txt"), "*start\nend\n")
    _expect_equal(String(GameMetadata.inspect(rfvp_root).engine), "onscripter", "ONS marker unchanged")
    _write_hcb(rfvp_root.path_join("Script.HCB"), 7)
    var rfvp := GameMetadata.inspect(rfvp_root)
    _expect_equal(String(rfvp.engine), "rfvp", "uppercase HCB engine")
    _expect_equal(String(rfvp.launchFile), "Script.HCB", "uppercase HCB launch file")
    _write_hcb(rfvp_root.path_join("Other.hcb"), 7)
    _expect_equal(
        String(GameMetadata.inspect(rfvp_root.path_join("Script.HCB")).launchFile),
        "Script.HCB",
        "explicit HCB wins"
    )
    _write_hcb(rfvp_root.path_join("Script.HCB"), 255)
    _expect_equal(String(GameMetadata.inspect(rfvp_root).launchFile), "Other.hcb", "invalid mode rejected")
    _write(rfvp_root.path_join("Other.hcb"), "not an HCB")
    _expect_equal(
        String(GameMetadata.inspect(rfvp_root).engine),
        "onscripter",
        "invalid HCB does not claim another runtime"
    )

    _write_hcb(rfvp_root.path_join("Visible.hcb"), 7)
    _write_hcb(rfvp_root.path_join(".Hidden.hcb"), 7)
    _expect_true(GameMetadata.hcb_launch_files(rfvp_root).has(".Hidden.hcb"), "hidden HCB selectable")
    _expect_equal(String(GameMetadata.inspect(rfvp_root).launchFile), "Visible.hcb", "ordinary default without language guessing")
    _expect_equal(String(GameMetadata.inspect(rfvp_root.path_join(".Hidden.hcb")).launchFile), ".Hidden.hcb", "explicit hidden script retained")

    _remove_tree(fixture_root)
    if failures == 0:
        print("game_metadata_test: PASS")
        quit(0)
    else:
        quit(1)


func _write(path: String, contents: String) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    if file == null:
        push_error("game_metadata_test: could not create %s" % path)
        failures += 1
        return
    file.store_string(contents)


func _write_hcb(path: String, mode: int) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    if file == null:
        push_error("game_metadata_test: could not create %s" % path)
        failures += 1
        return
    file.store_32(8) # descriptor offset
    file.store_buffer(PackedByteArray([1, 0, 0, 4])) # init_stack; return
    file.store_32(4) # entry point
    file.store_16(0)
    file.store_16(0)
    file.store_8(mode)
    file.store_8(0)
    file.store_8(1)
    file.store_8(0) # empty title
    file.store_16(0) # syscalls
    file.store_16(0) # custom syscalls


func _remove_tree(path: String) -> void:
    var dir := DirAccess.open(path)
    if dir == null:
        return
    dir.list_dir_begin()
    var entry := dir.get_next()
    while not entry.is_empty():
        var child := path.path_join(entry)
        if dir.current_is_dir():
            _remove_tree(child)
        else:
            DirAccess.remove_absolute(child)
        entry = dir.get_next()
    dir.list_dir_end()
    DirAccess.remove_absolute(path)


func _expect_equal(actual: String, expected: String, label: String) -> void:
    if actual == expected:
        return
    push_error(
        "game_metadata_test: %s: expected %s, got %s" % [label, expected, actual]
    )
    failures += 1


func _expect_true(actual: bool, label: String) -> void:
    if actual:
        return
    push_error("game_metadata_test: %s: expected true" % label)
    failures += 1
