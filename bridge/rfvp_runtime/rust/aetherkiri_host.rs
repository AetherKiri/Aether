// SPDX-License-Identifier: MPL-2.0
// AetherKiri's embedded host for the pinned rfvp runtime. Compiled inside the
// build-tree copy of rfvp so no private Rust layout crosses the C ABI.
use crate::{
    font::Font,
    host_api::std_fs::StdDir,
    script::{
        global::GLOBAL,
        parser::{Nls, Parser},
    },
    soft_render::{create_soft_renderer, PixelFormat, SoftRenderer},
    subsystem::{
        anzu_scene::AnzuScene,
        global_savedata::{save_global_savedata_v1, try_load_global_savedata_v1},
        resources::{
            input_manager::KeyCode, motion_manager::DissolveType, thread_manager::ThreadManager,
            vfs::Vfs, window::Window,
        },
        save_state::SaveStateSnapshotV1,
        scene::{SceneAction, SceneMachine},
        scheduler::Scheduler,
        world::GameData,
    },
    vm_runner::VmRunner,
};
use anyhow::{anyhow, ensure, Context, Result};
use std::{
    collections::VecDeque,
    ffi::{c_char, c_void, CStr, CString},
    fs,
    panic::{catch_unwind, AssertUnwindSafe},
    path::{Path, PathBuf},
    ptr,
    str::FromStr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

const MAX_SCRIPT: u64 = 64 * 1024 * 1024;
const HOST_GPU_CALLBACKS_API_VERSION: u32 = 0x01000000;

#[cfg(target_os = "android")]
static ANDROID_CONTEXT: std::sync::Once = std::sync::Once::new();

/// # Safety
/// The host retains the JavaVM and a global Application reference for the
/// process lifetime. Initialize before creating the first audio manager.
#[cfg(target_os = "android")]
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_initialize_android(
    vm: *mut c_void,
    application: *mut c_void,
) -> bool {
    if vm.is_null() || application.is_null() {
        return false;
    }
    catch_unwind(|| {
        ANDROID_CONTEXT.call_once(|| unsafe {
            ndk_context::initialize_android_context(vm, application);
        });
    })
    .is_ok()
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct HostGpuRect {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct HostGpuPoint {
    pub x: f64,
    pub y: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct HostGpuCallbacks {
    pub(crate) struct_size: u32,
    pub(crate) api_version: u32,
    pub create_rgba: Option<unsafe extern "C" fn(u32, u32, *const c_void, u32) -> u64>,
    pub release_texture: Option<unsafe extern "C" fn(u64)>,
    pub update_rgba:
        Option<unsafe extern "C" fn(u64, *const c_void, u32, *const HostGpuRect) -> bool>,
    pub clear_rgba: Option<unsafe extern "C" fn(u64, u32, *const HostGpuRect) -> bool>,
    pub draw_triangles: Option<
        unsafe extern "C" fn(
            u64,
            u64,
            u32,
            *const HostGpuRect,
            *const HostGpuPoint,
            *const HostGpuPoint,
            f32,
            u32,
        ) -> bool,
    >,
    pub read_rgba: Option<unsafe extern "C" fn(u64, *mut c_void, usize, u32) -> bool>,
    pub begin_batch: Option<unsafe extern "C" fn() -> u64>,
    pub end_batch: Option<unsafe extern "C" fn(u64) -> bool>,
    pub flush: Option<unsafe extern "C" fn() -> bool>,
}
impl HostGpuCallbacks {
    fn valid(&self) -> bool {
        self.struct_size >= std::mem::size_of::<Self>() as u32
            && self.api_version == HOST_GPU_CALLBACKS_API_VERSION
            && self.create_rgba.is_some()
            && self.release_texture.is_some()
            && self.update_rgba.is_some()
            && self.clear_rgba.is_some()
            && self.draw_triangles.is_some()
            && self.read_rgba.is_some()
            && self.begin_batch.is_some()
            && self.end_batch.is_some()
            && self.flush.is_some()
    }
}

static ROOTS: Mutex<Option<(PathBuf, PathBuf)>> = Mutex::new(None);
pub fn game_root() -> Option<PathBuf> {
    ROOTS.lock().unwrap().as_ref().map(|r| r.0.clone())
}
pub fn save_root() -> Option<PathBuf> {
    ROOTS.lock().unwrap().as_ref().map(|r| r.1.clone())
}
struct RootsGuard;
impl Drop for RootsGuard {
    fn drop(&mut self) {
        *ROOTS.lock().unwrap() = None;
    }
}
fn save_identity(game: &Path, script: &Path, nls: Nls) -> String {
    let identity = format!("{}\0{}\0{nls:?}", game.display(), script.display());
    let hash = identity.bytes().fold(0xcbf29ce484222325u64, |h, b| {
        (h ^ b as u64).wrapping_mul(0x100000001b3)
    });
    format!("{hash:016x}")
}

// Check each bank component before traversing it. A missing directory is
// different from a directory redirected by a link or an I/O error.
fn save_directory_exists(path: &Path) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(info) => {
            ensure!(
                info.is_dir(),
                "Unsafe RFVP save directory: {}",
                path.display()
            );
            Ok(true)
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error).with_context(|| format!("Inspect {}", path.display())),
    }
}

fn prepare_game_local_saves(
    game: &Path,
    script: &Path,
    nls: Nls,
    legacy: &Path,
) -> Result<PathBuf> {
    let relative = script
        .strip_prefix(game)
        .context("RFVP save script is outside the game directory")?;
    let component = relative.to_string_lossy().replace('\\', "/");
    let name = save_identity(Path::new(""), Path::new(&component), nls);
    let parent = game.join("savedata");
    let engine = parent.join("rfvp");
    for dir in [&parent, &engine] {
        if !save_directory_exists(dir)? {
            fs::create_dir(dir).with_context(|| format!("Create {}", dir.display()))?;
        }
    }
    let bank = engine.join(name);
    if save_directory_exists(&bank)? && fs::read_dir(&bank)?.next().transpose()?.is_some() {
        let slot_dir = bank.join("save");
        if save_directory_exists(&slot_dir)? {
            for entry in fs::read_dir(&slot_dir)? {
                let entry = entry?;
                ensure!(
                    !entry.file_type()?.is_symlink(),
                    "Symbolic link in RFVP save bank: {}",
                    entry.path().display()
                );
            }
        } else {
            fs::create_dir(&slot_dir)?;
        }
        return Ok(bank);
    }
    let timestamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_nanos();
    let stage = engine.join(format!(
        ".aether-rfvp-stage-{}-{timestamp}",
        std::process::id()
    ));
    fs::create_dir(&stage)?;
    let result = (|| -> Result<()> {
        let target = stage.join("save");
        fs::create_dir(&target)?;
        if save_directory_exists(legacy)? {
            let source = legacy.join("save");
            if save_directory_exists(&source)? {
                for entry in fs::read_dir(&source)? {
                    let entry = entry?;
                    if entry.file_type()?.is_file() {
                        fs::copy(entry.path(), target.join(entry.file_name()))?;
                    }
                }
            }
        }
        fs::write(
            stage.join(".aether-local-bank-v1"),
            b"Aether game-local save bank 1\n",
        )?;
        if save_directory_exists(&bank)? {
            fs::remove_dir(&bank)?;
        }
        fs::rename(&stage, &bank)?;
        Ok(())
    })();
    if let Err(error) = result {
        let _ = fs::remove_dir_all(&stage);
        return Err(error).with_context(|| format!("Migrate RFVP saves to {}", bank.display()));
    }
    Ok(bank)
}

#[cfg(test)]
mod save_migration_tests {
    use super::*;

    #[test]
    fn host_rfvp_migrates_only_the_matching_save_bank() -> Result<()> {
        struct Fixture(PathBuf);
        impl Drop for Fixture {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_nanos();
        let base = std::env::temp_dir().join(format!("aether-rfvp-save-{}-{stamp}", std::process::id()));
        fs::create_dir(&base)?;
        let _fixture = Fixture(base.clone());
        let game = base.join("installed");
        let script = game.join("scenario/story.hcb");
        fs::create_dir_all(game.join("scenario"))?;
        fs::write(&script, b"script fixture")?;
        let nls = Nls::from_str("sjis")?;
        let legacy = base.join("app/rfvp").join(save_identity(&game, &script, nls));
        fs::create_dir_all(legacy.join("save"))?;
        fs::write(legacy.join("save/rfvp_global.bin"), b"previous progress")?;
        fs::write(legacy.join("not-a-save.txt"), b"do not migrate")?;

        let obstruction = game.join("savedata");
        fs::write(&obstruction, b"not a directory")?;
        assert!(prepare_game_local_saves(&game, &script, nls, &legacy).is_err());
        assert_eq!(fs::read(legacy.join("save/rfvp_global.bin"))?, b"previous progress");
        fs::remove_file(obstruction)?;

        let bank = prepare_game_local_saves(&game, &script, nls, &legacy)?;
        let progress = bank.join("save/rfvp_global.bin");
        assert_eq!(fs::read(&progress)?, b"previous progress");
        assert!(!bank.join("not-a-save.txt").exists());
        fs::write(&progress, b"local progress")?;
        assert_eq!(prepare_game_local_saves(&game, &script, nls, &legacy)?, bank);
        assert_eq!(fs::read(&progress)?, b"local progress");
        assert_eq!(fs::read(legacy.join("save/rfvp_global.bin"))?, b"previous progress");

        let moved = base.join("moved");
        let relative_bank = bank.strip_prefix(&game)?.to_owned();
        fs::rename(&game, &moved)?;
        let reopened = prepare_game_local_saves(&moved, &moved.join("scenario/story.hcb"), nls, &legacy)?;
        assert_eq!(reopened, moved.join(relative_bank));
        assert_eq!(fs::read(reopened.join("save/rfvp_global.bin"))?, b"local progress");
        Ok(())
    }
}

impl RootsGuard {
    fn install(
        game: &Path,
        script: &Path,
        nls: Nls,
        writable: &Path,
        game_local_saves: bool,
    ) -> Result<Self> {
        let mut roots = ROOTS.lock().unwrap();
        ensure!(roots.is_none(), "Only one rfvp game may be open at a time");
        let legacy = writable.join("rfvp").join(save_identity(game, script, nls));
        let saves = if game_local_saves {
            prepare_game_local_saves(game, script, nls, &legacy)?
        } else {
            fs::create_dir_all(legacy.join("save"))?;
            legacy
        };
        *roots = Some((game.to_owned(), saves));
        Ok(Self)
    }
}

static LOGS: Mutex<VecDeque<(u32, String)>> = Mutex::new(VecDeque::new());
struct Logger;
static LOGGER: Logger = Logger;
impl log::Log for Logger {
    fn enabled(&self, m: &log::Metadata) -> bool {
        m.level() <= log::Level::Info
    }
    fn log(&self, r: &log::Record) {
        if !self.enabled(r.metadata()) {
            return;
        }
        let mut text = format!("{}: {}", r.target(), r.args());
        if text.len() > 3500 {
            let mut end = 3500;
            while !text.is_char_boundary(end) {
                end -= 1;
            }
            text.truncate(end);
        }
        if let Ok(mut logs) = LOGS.lock() {
            if logs.len() == 256 {
                logs.pop_front();
            }
            logs.push_back((
                match r.level() {
                    log::Level::Error => 5,
                    log::Level::Warn => 4,
                    log::Level::Info => 3,
                    log::Level::Debug => 2,
                    log::Level::Trace => 1,
                },
                text,
            ));
        }
    }
    fn flush(&self) {}
}

fn script_path(path: &Path, startup: &str) -> Result<(PathBuf, PathBuf)> {
    let explicit = if path.is_file() {
        Some(path.to_owned())
    } else {
        None
    };
    let root = fs::canonicalize(if explicit.is_some() {
        path.parent().unwrap()
    } else {
        path
    })?;
    ensure!(root.is_dir(), "Game root is not a directory");
    if !startup.is_empty() {
        let candidate = fs::canonicalize(root.join(startup))?;
        ensure!(
            candidate.starts_with(&root),
            "Startup script must be inside the game directory"
        );
        ensure!(
            candidate
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("hcb")),
            "Select an HCB script"
        );
        return Ok((root, candidate));
    }
    if let Some(file) = explicit {
        if file
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("hcb"))
        {
            return Ok((root, fs::canonicalize(file)?));
        }
        ensure!(
            file.extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("exe")),
            "Select an HCB script, an executable beside it, or a game directory"
        );
    }
    let mut candidates = Vec::new();
    for entry in fs::read_dir(&root)? {
        let path = entry?.path();
        if path.is_file()
            && path
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("hcb"))
        {
            candidates.push(path);
        }
    }
    ensure!(
        candidates.len() == 1,
        "Expected one HCB script; select a specific HCB when several exist"
    );
    Ok((root, candidates.remove(0)))
}
fn parse(path: &Path, nls: Nls) -> Result<Parser> {
    let size = fs::metadata(path)?.len();
    ensure!(
        size >= 17 && size <= MAX_SCRIPT,
        "Invalid or oversized HCB script"
    );
    let parser = Parser::new(path, nls)?;
    ensure!(
        parser.entry_point >= 4
            && parser.entry_point < parser.sys_desc_offset
            && parser.sys_desc_offset < size as u32
            && parser.get_game_mode() <= 15,
        "Invalid HCB entry point or resolution"
    );
    Ok(parser)
}

include!("input_host.rs");

struct Core {
    world: Box<GameData>,
    parser: Parser,
    vm: VmRunner,
    scene: SceneMachine,
    scheduler: Scheduler,
    renderer: SoftRenderer,
    size: (u32, u32),
    serial: u64,
    pointer_input: HostPointerInput,
    paused: bool,
    paused_at: Option<Instant>,
    dissolve: DissolveType,
    dissolve2: bool,
    // Rust drops fields in declaration order: paths outlive the world and audio.
    _roots: RootsGuard,
}
impl Core {
    fn new(
        path: &Path,
        startup: &str,
        writable: &Path,
        game_local_saves: bool,
        font: &str,
        nls: Nls,
        gpu: Option<HostGpuCallbacks>,
        require_gpu: bool,
    ) -> Result<Self> {
        ensure!(
            !writable.as_os_str().is_empty(),
            "A writable save directory is required"
        );
        let (root, script) = script_path(path, startup)?;
        let parser = parse(&script, nls)?;
        let roots = RootsGuard::install(&root, &script, nls, writable, game_local_saves)?;
        crate::subsystem::components::syscalls::legacy::reset_host_state();
        crate::subsystem::components::syscalls::utils::take_pending_exit_dialog_request();
        let mut storage = Box::<GameData>::new_uninit();
        // Upstream in-place initialization avoids placing the large world on
        // the host's (especially mobile) stack.
        let mut world = unsafe {
            GameData::init_default_in_place(storage.as_mut_ptr());
            storage.assume_init()
        };
        world.vfs = Vfs::from_dir(nls, Arc::new(StdDir::new(root)))?;
        world.save_manager.set_storage(Some(Arc::new(StdDir::new(
            save_root().expect("rfvp save root not installed"),
        ))));
        world.nls = nls;
        let size = parser.get_screen_size();
        world.set_window(Window::new(size, 1.0));
        world.set_can_fullscreen(false);
        if !font.is_empty() {
            let bytes = fs::read(font).context("Read runtime font")?;
            world
                .fontface_manager
                .set_host_font(Font::from_vec(bytes).map_err(|_| anyhow!("Invalid runtime font"))?);
        }
        world.fontface_manager.init_fontface()?;
        GLOBAL.lock().unwrap().init_with(
            parser.get_non_volatile_global_count(),
            parser.get_volatile_global_count(),
        );
        try_load_global_savedata_v1(&mut world).context("Load rfvp global save")?;
        let mut vm = VmRunner::new(ThreadManager::new());
        vm.start_main(parser.get_entry_point());
        let mut scene = SceneMachine {
            current_scene: Some(Box::<AnzuScene>::default()),
        };
        scene.apply_scene_action(SceneAction::Start, &mut world);
        let mut renderer = create_soft_renderer(size.0, size.1, PixelFormat::Rgba8)?;
        let gpu_installed = gpu.is_some_and(|callbacks| renderer.install_host_gpu(callbacks));
        ensure!(
            !require_gpu || gpu_installed,
            "Godot GPU Bridge is unavailable for rfvp"
        );
        if gpu.is_some() && !gpu_installed {
            log::warn!("rfvp GPU renderer initialization failed; using CPU fallback");
        }
        Ok(Self {
            world,
            parser,
            vm,
            scene,
            scheduler: Scheduler::default(),
            renderer,
            size,
            serial: 0,
            pointer_input: HostPointerInput::default(),
            paused: false,
            paused_at: None,
            dissolve: DissolveType::None,
            dissolve2: false,
            _roots: roots,
        })
    }
    fn step(&mut self, delta: u32) -> Result<i32> {
        if self.paused {
            return Ok(0);
        }
        let gd = &mut *self.world;
        self.pointer_input.apply_frame(&mut gd.inputs_manager, self.size);
        gd.motion_manager.text_manager.set_render_scale(1.0);
        gd.time_mut_ref()
            .set_external_delta(Duration::from_millis(delta as u64));
        gd.time_mut_ref().frame();
        gd.timer_manager.tick(delta);
        gd.inputs_manager.begin_frame();
        gd.video_manager.tick(&mut gd.motion_manager)?;
        let dissolve = gd.motion_manager.get_dissolve_type();
        let dissolve2 = gd.motion_manager.is_dissolve2_transitioning();
        let done = (self.dissolve != DissolveType::None
            && self.dissolve != DissolveType::Static
            && (dissolve == DissolveType::None || dissolve == DissolveType::Static))
            || (self.dissolve2 && !dissolve2);
        self.dissolve = dissolve;
        self.dissolve2 = dissolve2;
        gd.set_current_thread(0);
        gd.set_halt(false);
        if done {
            self.vm.tick(gd, &mut self.parser, 0)?;
        }
        self.vm.tick(gd, &mut self.parser, delta as u64)?;
        // Legacy native dialogs need a host UI. Report the boundary instead of
        // leaving the VM waiting forever for an invisible standalone window.
        ensure!(crate::subsystem::components::syscalls::legacy::take_pending_save_load_request().is_none(),
            "This game requires an rfvp legacy native save/load dialog, which is not supported by this host yet");
        if crate::subsystem::components::syscalls::utils::take_pending_exit_dialog_request() {
            return Ok(1);
        }
        self.scene.apply_scene_action(SceneAction::Update, gd);
        self.scheduler.execute(gd);
        self.scene.apply_scene_action(SceneAction::LateUpdate, gd);
        self.scene.apply_scene_action(SceneAction::EndFrame, gd);
        gd.inputs_manager.frame_reset();
        // Match upstream: SaveCreate captures the frame last shown, before a
        // script's newly opened menu replaces the gameplay thumbnail.
        self.save_capture()?;
        self.renderer.render_frame(&self.world.motion_manager)?;
        self.serial = self.serial.wrapping_add(1).max(1);
        Ok(
            if self.world.get_lock_scripter() && self.world.get_main_thread_exited() {
                1
            } else {
                0
            },
        )
    }
    fn save_capture(&mut self) -> Result<()> {
        let gd = &mut *self.world;
        let nls = gd.nls;
        if let Some((slot, w, h)) = gd.save_manager.pending_save_capture() {
            ensure!(
                w > 0 && h > 0 && w <= 4096 && h <= 4096,
                "Invalid save thumbnail size"
            );
            ensure!(
                self.renderer.sync_host_gpu_framebuffer(),
                "Read rfvp GPU frame for save thumbnail"
            );
            let source = image::RgbaImage::from_raw(
                self.size.0,
                self.size.1,
                self.renderer.framebuffer().pixels().to_vec(),
            )
            .unwrap();
            let thumbnail =
                image::imageops::resize(&source, w, h, image::imageops::FilterType::Triangle);
            gd.save_manager
                .set_wall_time(Some(crate::utils::file::local_wall_time()));
            let state = SaveStateSnapshotV1::capture(gd);
            if slot == u32::MAX {
                gd.save_manager.finalize_local_savedata_prepare(
                    nls,
                    w,
                    h,
                    thumbnail.as_raw(),
                    Some(&state),
                )?;
            } else {
                gd.save_manager
                    .finalize_save_write(nls, w, h, thumbnail.as_raw(), Some(&state))?;
                save_global_savedata_v1(gd)?;
                gd.save_manager.consume_save_write_result();
            }
        }
        if gd.save_manager.try_commit_local_savedata(nls)? {
            save_global_savedata_v1(gd)?;
            // Match upstream's application loop: completing one write must
            // release the request so a later menu SaveWrite can commit again.
            // Keep local_saved intact; it is the pre-menu gameplay snapshot.
            gd.save_manager.consume_save_write_result();
        }
        Ok(())
    }
    fn pause(&mut self, paused: bool) -> Result<i32> {
        if self.paused == paused {
            return Ok(0);
        }
        let elapsed = if paused {
            self.paused_at = Some(Instant::now());
            Duration::ZERO
        } else {
            self.paused_at
                .take()
                .map_or(Duration::ZERO, |t| t.elapsed())
        };
        self.world.video_manager.pause_host(paused, elapsed);
        // BGM, effects and movie soundtracks share the upstream audio backend.
        self.world.audio_manager().backend().pause_host(paused);
        self.pointer_input.cancel(&mut self.world.inputs_manager);
        self.paused = paused;
        Ok(0)
    }
}
impl Drop for Core {
    fn drop(&mut self) {
        let gd = &mut *self.world;
        gd.video_manager.stop(&mut gd.motion_manager);
        if let Err(e) = save_global_savedata_v1(gd) {
            log::error!("Save on shutdown: {e:#}");
        }
    }
}

struct Session {
    core: Option<Core>,
    gpu: Option<HostGpuCallbacks>,
    error: CString,
    poisoned: bool,
}
impl Session {
    fn core(&mut self) -> Result<&mut Core> {
        self.core
            .as_mut()
            .ok_or_else(|| anyhow!("No rfvp game is open"))
    }
}
unsafe fn string<'a>(p: *const c_char) -> Result<&'a str> {
    if p.is_null() {
        return Ok("");
    }
    Ok(CStr::from_ptr(p).to_str()?)
}
unsafe fn call(p: *mut c_void, f: impl FnOnce(&mut Session) -> Result<i32>) -> i32 {
    let Some(s) = (p as *mut Session).as_mut() else {
        return -1;
    };
    if s.poisoned {
        return -5;
    }
    match catch_unwind(AssertUnwindSafe(|| f(s))) {
        Ok(Ok(code)) => {
            s.error = CString::default();
            code
        }
        Ok(Err(e)) => {
            s.error = CString::new(format!("{e:#}").replace('\0', " ")).unwrap();
            -4
        }
        Err(_) => {
            s.poisoned = true;
            s.error = CString::new("rfvp panicked; close this runtime before retrying").unwrap();
            -5
        }
    }
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_new(gpu_callbacks: *const HostGpuCallbacks) -> *mut c_void {
    let _ = log::set_logger(&LOGGER).map(|_| log::set_max_level(log::LevelFilter::Info));
    let gpu = gpu_callbacks
        .as_ref()
        .copied()
        .filter(HostGpuCallbacks::valid);
    Box::into_raw(Box::new(Session {
        core: None,
        gpu,
        error: CString::default(),
        poisoned: false,
    }))
    .cast()
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_free(p: *mut c_void) {
    if !p.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(Box::from_raw(p as *mut Session))));
    }
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_probe(path: *const c_char) -> i32 {
    catch_unwind(|| {
        let (root, script) = script_path(Path::new(string(path)?), "")?;
        let _ = root;
        parse(&script, Nls::ShiftJIS)?;
        Ok::<_, anyhow::Error>(95)
    })
    .ok()
    .and_then(Result::ok)
    .unwrap_or(0)
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_open(
    p: *mut c_void,
    path: *const c_char,
    script: *const c_char,
    writable: *const c_char,
    font: *const c_char,
    encoding: *const c_char,
    renderer: *const c_char,
    game_local_saves: u32,
) -> i32 {
    call(p, |s| {
        ensure!(s.core.is_none(), "Close the current game before reopening");
        #[cfg(target_os = "android")]
        ensure!(
            ANDROID_CONTEXT.is_completed(),
            "RFVP Android audio context is missing"
        );
        let renderer = string(renderer)?;
        let (gpu, require_gpu) = match renderer {
            "auto" => (s.gpu, false),
            "gpu" => (s.gpu, true),
            "cpu" => (None, false),
            _ => return Err(anyhow!("rfvp renderer must be auto, gpu or cpu")),
        };
        s.core = Some(Core::new(
            Path::new(string(path)?),
            string(script)?,
            Path::new(string(writable)?),
            game_local_saves != 0,
            string(font)?,
            Nls::from_str(string(encoding)?)?,
            gpu,
            require_gpu,
        )?);
        Ok(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_tick(p: *mut c_void, delta: u32) -> i32 {
    call(p, |s| s.core()?.step(delta))
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_pause(p: *mut c_void, paused: u32) -> i32 {
    call(p, |s| s.core()?.pause(paused != 0))
}
fn key(code: i32) -> Option<KeyCode> {
    Some(match code {
        16 => KeyCode::Shift,
        17 => KeyCode::Ctrl,
        13 => KeyCode::Enter,
        27 => KeyCode::Esc,
        32 => KeyCode::Space,
        9 => KeyCode::Tab,
        37 => KeyCode::LeftArrow,
        38 => KeyCode::UpArrow,
        39 => KeyCode::RightArrow,
        40 => KeyCode::DownArrow,
        112 => KeyCode::F1,
        113 => KeyCode::F2,
        114 => KeyCode::F3,
        115 => KeyCode::F4,
        116 => KeyCode::F5,
        117 => KeyCode::F6,
        118 => KeyCode::F7,
        119 => KeyCode::F8,
        120 => KeyCode::F9,
        121 => KeyCode::F10,
        122 => KeyCode::F11,
        123 => KeyCode::F12,
        _ => return None,
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_input(
    p: *mut c_void,
    kind: u32,
    x: f64,
    y: f64,
    button: i32,
    code: i32,
    modifiers: u32,
    wheel: f64,
) -> i32 {
    call(p, |s| {
        let core = s.core()?;
        if core.paused {
            return Ok(0);
        }
        ensure!(
            x.is_finite() && y.is_finite() && wheel.is_finite(),
            "Invalid input coordinates"
        );
        if modifiers & (1 << 30) != 0 {
            core.pointer_input.cancel(&mut core.world.inputs_manager);
            return Ok(0);
        }
        if (1..=4).contains(&kind) {
            core.pointer_input.enqueue(PointerEvent {
                kind, x: x as i32, y: y as i32, button,
                wheel: wheel.round().clamp(-1200.0, 1200.0) as i32,
            })?;
            return Ok(0);
        }
        let input = &mut core.world.inputs_manager;
        match kind {
            5 => {
                if let Some(key) = key(code) {
                    input.notify_keycode_down(key, false);
                }
            }
            6 => {
                if let Some(key) = key(code) {
                    input.notify_keycode_up(key);
                }
            }
            8 => {
                input.notify_keycode_down(KeyCode::Esc, false);
                input.notify_keycode_up(KeyCode::Esc);
            }
            _ => return Ok(-3),
        }
        Ok(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_frame(
    p: *mut c_void,
    w: *mut u32,
    h: *mut u32,
    serial: *mut u64,
) -> i32 {
    if w.is_null() || h.is_null() || serial.is_null() {
        return -1;
    }
    call(p, |s| {
        let c = s.core()?;
        *w = c.size.0;
        *h = c.size.1;
        *serial = c.serial;
        Ok(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_gpu_frame(
    p: *mut c_void,
    texture: *mut u64,
    w: *mut u32,
    h: *mut u32,
    serial: *mut u64,
) -> i32 {
    if texture.is_null() || w.is_null() || h.is_null() || serial.is_null() {
        return -1;
    }
    call(p, |s| {
        let c = s.core()?;
        let Some(handle) = c.renderer.host_gpu_texture() else {
            return Ok(-3);
        };
        *texture = handle;
        *w = c.size.0;
        *h = c.size.1;
        *serial = c.serial;
        Ok(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_read(p: *mut c_void, output: *mut c_void, size: usize) -> i32 {
    if output.is_null() {
        return -1;
    }
    call(p, |s| {
        let renderer = &mut s.core()?.renderer;
        ensure!(renderer.sync_host_gpu_framebuffer(), "Read rfvp GPU frame");
        let bytes = renderer.framebuffer().pixels();
        ensure!(size >= bytes.len(), "Frame buffer is too small");
        ptr::copy_nonoverlapping(bytes.as_ptr(), output.cast(), bytes.len());
        Ok(0)
    })
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_error(p: *mut c_void) -> *const c_char {
    (p as *const Session)
        .as_ref()
        .map_or(ptr::null(), |s| s.error.as_ptr())
}
#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_debug(
    p: *mut c_void, output: *mut c_char, size: u32, written: *mut u32,
) -> i32 {
    if !written.is_null() { *written = 0; }
    if output.is_null() || written.is_null() { return -1; }
    call(p, |session| {
        let core = session.core()?;
        let globals = GLOBAL.lock().unwrap();
        let bytes = serde_json::to_vec(&serde_json::json!({
            "runtime": "rfvp", "frame_serial": core.serial,
            "global_base": globals.non_volatile_count(),
            "game_globals": globals.snapshot_non_volatile(),
            "system_globals": globals.snapshot_volatile_globals(),
            "text": core.world.motion_manager.text_manager.host_text_diagnostics(),
        }))?;
        if bytes.len() >= size as usize { return Ok(-1); }
        ptr::copy_nonoverlapping(bytes.as_ptr(), output.cast(), bytes.len());
        *output.add(bytes.len()) = 0;
        *written = bytes.len() as u32;
        Ok(0)
    })
}

#[no_mangle]
pub unsafe extern "C" fn aether_rfvp_log(output: *mut c_char, size: usize) -> u32 {
    if output.is_null() || size < 4096 {
        return 0;
    }
    if let Ok(mut logs) = LOGS.lock() {
        if let Some((level, text)) = logs.pop_front() {
            ptr::copy_nonoverlapping(text.as_ptr(), output.cast(), text.len());
            *output.add(text.len()) = 0;
            return level;
        }
    }
    *output = 0;
    0
}

#[cfg(test)]
mod host_syscall_contract_tests {
    use crate::script::{global::{Global, GLOBAL}, Variant};
    use crate::subsystem::{
        components::syscalls::{color, graph, timer},
        resources::color_manager::ColorItem,
        world::GameData,
    };

    fn game() -> Box<GameData> {
        // Match host startup without placing the large GameData on the test stack.
        let mut storage = Box::<GameData>::new_uninit();
        unsafe {
            // The allocation is aligned and writable; this initializes every field.
            GameData::init_default_in_place(storage.as_mut_ptr());
            storage.assume_init()
        }
    }

    fn rgba(color: &ColorItem) -> [u8; 4] {
        [color.get_r(), color.get_g(), color.get_b(), color.get_a()]
    }

    struct RestoreGlobals(Option<Global>);
    impl Drop for RestoreGlobals {
        fn drop(&mut self) {
            *GLOBAL.lock().unwrap_or_else(|error| error.into_inner()) = self.0.take().unwrap();
        }
    }

    #[test]
    fn host_encoding_decodes_script_and_encodes_save_strings() {
        use crate::{script::parser::Nls, text_codec};

        for (encoding, bytes, text) in [
            ("cp949", &b"\xc7\xd1\xb1\xdb\x81\x41"[..], "한글갂"),
            ("big5", &b"\xc1\x63\xc5\xe9"[..], "繁體"),
        ] {
            let nls = encoding.parse::<Nls>().unwrap();
            assert_eq!(text_codec::decode(nls, bytes), (text.to_owned(), false));
            assert_eq!(text_codec::encode(nls, text), bytes);
        }
    }

    #[test]
    fn tile_minus_one_uses_volatile_color_and_color_set_rejects_signed_ids() {
        let mut game = game();
        // The host suite runs serially; restore global state even if an assertion fails.
        let _restore = RestoreGlobals(Some(std::mem::replace(
            &mut *GLOBAL.lock().unwrap(), Global::new(),
        )));
        {
            let mut globals = GLOBAL.lock().unwrap();
            globals.init_with(20, 16);
            for (index, value) in [257, -1, 258, 384].into_iter().enumerate() {
                globals.set(25 + index as u16, Variant::Int(value));
                globals.set(5 + index as u16, Variant::Int(99));
            }
        }
        color::color_set(&mut game, &Variant::Int(255), &Variant::Int(12),
            &Variant::Int(34), &Variant::Int(56), &Variant::Int(78)).unwrap();
        graph::prim_set_tile(&mut game, &Variant::Int(1), &Variant::Int(-1),
            &Variant::Nil, &Variant::Nil, &Variant::Int(4), &Variant::Int(4)).unwrap();
        let tile = game.motion_manager.prim_manager.get_prim_immutable(1).get_tile();
        assert_eq!(tile, -1);
        assert_eq!(rgba(&game.motion_manager.color_manager.tile_color(tile)), [1, 255, 2, 128]);
        assert_eq!(rgba(&game.motion_manager.color_manager.tile_color(255)), [12, 34, 56, 78]);
        let zero = rgba(game.motion_manager.color_manager.get_entry(0));
        for id in [-1, -257, 256, 511, i32::MIN, i32::MAX] {
            let result = color::color_set(&mut game, &Variant::Int(id), &Variant::Int(9),
                &Variant::Int(9), &Variant::Int(9), &Variant::Int(9)).unwrap();
            assert!(matches!(result, Variant::Nil));
            assert_eq!(rgba(game.motion_manager.color_manager.get_entry(255)), [12, 34, 56, 78]);
            assert_eq!(rgba(game.motion_manager.color_manager.get_entry(0)), zero);
        }
        assert_eq!(rgba(&game.motion_manager.color_manager.tile_color(-1)), [1, 255, 2, 128]);
        // The sentinel is resolved again each frame, not copied from palette entry 255.
        GLOBAL.lock().unwrap().set(25, Variant::Int(42));
        assert_eq!(rgba(&game.motion_manager.color_manager.tile_color(-1)), [42, 255, 2, 128]);
        assert_eq!(rgba(&game.motion_manager.color_manager.tile_color(255)), [12, 34, 56, 78]);
    }

    #[test]
    fn primitive_scales_clamp_ints_and_preserve_non_int_values() {
        let mut game = game();
        let id = Variant::Int(1);
        for (input, expected) in [(i32::MIN, 100), (0, 100), (99, 100), (100, 100),
            (1000, 1000), (10000, 10000), (10001, 10000), (i32::MAX, 10000)] {
            graph::prim_set_rs(&mut game, &id, &Variant::Int(-1), &Variant::Int(input)).unwrap();
            {
                let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
                assert_eq!((prim.get_factor_x(), prim.get_factor_y()), (expected, expected));
                assert_eq!(prim.get_rotation(), 3599);
                assert_ne!(prim.get_attr() & 0x40, 0);
            }
            graph::prim_set_rs2(&mut game, &id, &Variant::Nil,
                &Variant::Int(input), &Variant::Int(500)).unwrap();
            {
                let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
                assert_eq!((prim.get_factor_x(), prim.get_factor_y()), (expected, 500));
            }
            graph::prim_set_rs2(&mut game, &id, &Variant::Nil,
                &Variant::Int(700), &Variant::Int(input)).unwrap();
            let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
            assert_eq!((prim.get_factor_x(), prim.get_factor_y()), (700, expected));
        }
        for value in [Variant::Nil, Variant::True, Variant::Float(0.0)] {
            game.motion_manager.prim_manager.prim_set_scale(1, 50, 50);
            game.motion_manager.prim_manager.prim_set_rotation(1, 123);
            graph::prim_set_rs(&mut game, &id, &value, &value).unwrap();
            {
                let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
                assert_eq!((prim.get_factor_x(), prim.get_factor_y(), prim.get_rotation()), (50, 50, 123));
            }
            // Non-Int arguments retain each current axis even outside the Int clamp range.
            game.motion_manager.prim_manager.prim_set_scale(1, 50, 15000);
            graph::prim_set_rs2(&mut game, &id, &value, &value, &value).unwrap();
            let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
            assert_eq!((prim.get_factor_x(), prim.get_factor_y(), prim.get_rotation()), (50, 15000, 123));
        }
    }

    #[test]
    fn primitive_z_distinguishes_true_float_and_int() {
        let mut game = game();
        for (value, expected_z, enabled) in [
            (Variant::Int(-1), 100, true),
            (Variant::Int(500), 500, true),
            (Variant::Int(10001), 10000, true),
            (Variant::True, 777, true),
            (Variant::Float(1.0), 777, false),
            (Variant::Nil, 777, false),
        ] {
            game.motion_manager.prim_manager.prim_set_z(1, 777);
            game.motion_manager.prim_manager.prim_set_attr(1, 0x204);
            graph::prim_set_z(&mut game, &Variant::Int(1), &value).unwrap();
            let prim = game.motion_manager.prim_manager.get_prim_immutable(1);
            assert_eq!(prim.get_z(), expected_z);
            assert_eq!(prim.get_attr(), 0x240 | if enabled { 0x04 } else { 0 });
        }
    }

    #[test]
    fn timer_suspend_resumes_only_for_true() {
        let mut game = game();
        timer::timer_set(&mut game, &Variant::Int(1), &Variant::Int(1000)).unwrap();
        for value in [Variant::Nil, Variant::Int(0), Variant::Int(1),
            Variant::Float(1.0), Variant::String("true".to_string())] {
            timer::timer_suspend(&mut game, &value).unwrap();
            assert!(game.timer_manager.get_suspend());
            let elapsed = game.timer_manager.get_elapsed(1);
            game.timer_manager.tick(10);
            assert_eq!(game.timer_manager.get_elapsed(1), elapsed);
            timer::timer_suspend(&mut game, &Variant::True).unwrap();
            assert!(!game.timer_manager.get_suspend());
            game.timer_manager.tick(10);
            assert_eq!(game.timer_manager.get_elapsed(1), elapsed + 10);
            assert!(game.timer_manager.get_enabled(1));
        }
    }
}

#[cfg(test)]
mod host_text_metrics_tests {
    use crate::subsystem::resources::{
        color_manager::ColorItem,
        gaiji_manager::GaijiManager,
        text_manager::{FontEnumerator, TextManager, TextSlotSurfaceUpdate, FONTFACE_MS_GOTHIC},
    };

    #[test]
    fn metrics_only_matches_rasterized_bounds_and_advances() {
        // The prepared workspace replaces every built-in face with the OFL host font.
        let font = FontEnumerator::new().get_font(FONTFACE_MS_GOTHIC);
        let mut saw_coverage = false;
        for ch in ['A', 'g', 'é', 'あ', '漢', ' ', '\u{3000}', '\u{301}', '\0', '\u{10ffff}'] {
            for size in [1.0f32, 8.0, 15.25, 23.0, 37.5] {
                for (outline, shadow) in [(0.0f32, 0.0f32), (4.0, 7.0)] {
                    let effective = (0.95 * (size - outline * 0.5 - shadow * 0.25)).max(1.0);
                    let measured = font.metrics(ch, effective);
                    let (rasterized, bitmap) = font.rasterize(ch, effective);
                    assert_eq!(
                        (measured.xmin, measured.ymin, measured.width, measured.height),
                        (rasterized.xmin, rasterized.ymin, rasterized.width, rasterized.height),
                        "glyph {ch:?} at {effective}"
                    );
                    assert_eq!(measured.advance_width.to_bits(), rasterized.advance_width.to_bits());
                    assert_eq!(measured.advance_height.to_bits(), rasterized.advance_height.to_bits());
                    assert_eq!(bitmap.len(), rasterized.width * rasterized.height);
                    saw_coverage |= bitmap.iter().any(|alpha| *alpha != 0);
                }
            }
        }
        assert!(saw_coverage, "the fixture must exercise visible glyphs");
    }

    fn render_text(
        fonts: &FontEnumerator, content: &str, x: u16,
        outline: u8, shadow: u8, gap: i16, scale: f32,
    ) -> Vec<u8> {
        let mut text = TextManager::new();
        text.set_render_scale(scale);
        text.set_text_buff(0, 128, 64);
        text.set_text_size1(0, 23);
        text.set_text_font_idx1(0, FONTFACE_MS_GOTHIC);
        text.set_text_color1(0, &ColorItem::white());
        text.set_text_color2(0, &ColorItem::white());
        text.set_text_color3(0, &ColorItem::white());
        text.set_text_outline1(0, outline);
        text.set_text_shadow_dist(0, shadow);
        text.set_text_main_gap_x(0, gap);
        text.set_text_pos_x(0, x);
        text.set_text_pos_y(0, 8);
        text.set_text_content(0, content);
        let update = text.rasterize_slot_if_needed(0, fonts, &GaijiManager::new(), false).unwrap();
        let Some(TextSlotSurfaceUpdate::Pixels(info)) = update else {
            panic!("expected a visible text surface");
        };
        let width = (128.0 * scale) as usize;
        let height = (64.0 * scale) as usize;
        let mut canvas = vec![0u8; width * height * 4];
        let pixels = text.slot_rgba_bytes(0).unwrap();
        for row in 0..info.height as usize {
            let start = ((info.origin_y_px as usize + row) * width + info.origin_x_px as usize) * 4;
            let source = row * info.width as usize * 4;
            canvas[start..start + info.width as usize * 4]
                .copy_from_slice(&pixels[source..source + info.width as usize * 4]);
        }
        canvas
    }

    #[test]
    fn layout_reuses_raster_advance_without_duplicating_gap() {
        let fonts = FontEnumerator::new();
        let font = fonts.get_font(FONTFACE_MS_GOTHIC);
        for scale in [1.0f32, 2.0] {
            for (outline, shadow) in [(0u8, 0u8), (4, 4)] {
                let gap = 12;
                let effective = (0.95 * (23.0 - outline as f32 * 0.5 - shadow as f32 * 0.25)).max(1.0);
                // Independent reference: use the old rasterize-based measurement.
                let (metrics, _) = font.rasterize('M', effective);
                let extra = (2 * outline as i32 + shadow as i32 + 3) / 4;
                let advance = metrics.advance_width.ceil() as i32 + extra + gap;
                let actual = render_text(&fonts, "MM", 8, outline, shadow, gap as i16, scale);
                let mut expected = render_text(&fonts, "M", 8, outline, shadow, gap as i16, scale);
                let second = render_text(&fonts, "M", (8 + advance) as u16,
                    outline, shadow, gap as i16, scale);
                for (destination, source) in expected.chunks_exact_mut(4).zip(second.chunks_exact(4)) {
                    if source[3] != 0 {
                        assert_eq!(destination[3], 0, "reference glyphs must not overlap");
                        destination.copy_from_slice(source);
                    }
                }
                assert_eq!(actual, expected, "scale={scale}, outline={outline}, shadow={shadow}");
            }
        }
    }
}

#[cfg(test)]
mod host_startup_selection_tests {
    use super::script_path;
    use std::{fs, path::PathBuf, time::{SystemTime, UNIX_EPOCH}};

    struct TempGame(PathBuf);
    impl Drop for TempGame {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn explicit_startup_ignores_conflicting_or_invalid_config() {
        let unique = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let directory = std::env::temp_dir().join(format!("aether-rfvp-startup-{}-{unique}", std::process::id()));
        fs::create_dir(&directory).unwrap();
        let game = TempGame(directory);
        // This checks path selection only; synthetic empty files are not parsed as HCBs.
        fs::write(game.0.join("selected.hcb"), b"").unwrap();
        fs::write(game.0.join("other.hcb"), b"").unwrap();
        for config in ["[game]\nhcb = \"other.hcb\"\nnls = \"gbk\"\n", "this is [not valid TOML"] {
            fs::write(game.0.join("config.toml"), config).unwrap();
            let (root, script) = script_path(&game.0, "selected.hcb").unwrap();
            assert_eq!(root, fs::canonicalize(&game.0).unwrap());
            assert_eq!(script, root.join("selected.hcb"));
            assert!(script_path(&game.0, "").is_err(), "config must not resolve an ambiguous directory");
        }
    }
}
