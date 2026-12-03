//! Horizon on Xbox Series S (UWP `x86_64-uwp-windows-msvc`):
//! Static library crate linked into the C++/WinRT `CoreWindow` UWP shell.
#![cfg(all(target_os = "windows", target_vendor = "uwp"))]
#![allow(unsafe_code)]

use std::ffi::{CStr, c_char, c_void};
use std::path::{Path, PathBuf};
use std::ptr::NonNull;

use horizon_client::game;
use horizon_client::game::xbox_input::{
    self, UWP_BACKGROUND, XboxGamepadReading,
};
use horizon_client::{crash, logging};
use winit::platform::uwp::{UwpEvent, push_event, set_core_window};

static MOD_API_LEVEL: [u8; 27] = horizon_mods::api_level::MARK;

fn cstr_to_path(ptr: *const c_char) -> Option<PathBuf> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: caller guarantees NUL-terminated UTF-8 path string for the duration of this call.
    let s = unsafe { CStr::from_ptr(ptr) }.to_str().ok()?;
    let trimmed = s.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(PathBuf::from(trimmed))
    }
}

/// Checks if a directory contains prepared Horizon resources (`horizon-resources.json`).
fn has_resources(dir: &Path) -> bool {
    dir.join("horizon-resources.json").is_file()
}

/// Resolves the resources directory on Xbox Series S:
/// 1. The package itself: the shell passes `Package::Current().InstalledLocation()\\resources`,
///    where the build embedded them (the normal case: one .msix, nothing to copy).
/// 2. `LocalState\\resources`, only as a developer override when the package carries none.
fn resolve_resources(explicit: Option<&Path>, home: &Path) -> PathBuf {
    if let Some(p) = explicit.filter(|p| has_resources(p)) {
        return p.to_path_buf();
    }
    let local_res = home.join("resources");
    if has_resources(&local_res) {
        return local_res;
    }
    log::error!(
        "no horizon-resources.json in the package ({:?}) nor in {}",
        explicit,
        local_res.display()
    );
    explicit.map(Path::to_path_buf).unwrap_or(local_res)
}

/// Copies the shader packs the package ships (`<install>\shaderpacks`, beside `resources`) into
/// `LocalState\shaderpacks`, once each: a name the player already has is left untouched, so their
/// own edits and downloads win. Horizon's own packs carry no Mojang data, so they ride in the
/// .msix; the game's `shaderpacks` scanner then lists them beside any the player installed.
fn seed_shader_packs(home: &Path, bundled_resources: Option<&Path>) {
    // `bundled_resources` is `<install>\resources`; the packs sit beside it. Its parent is the
    // package's install folder (the `resources` component is dropped).
    log::info!(
        "shader packs: seeding from bundled_resources={:?} home={}",
        bundled_resources,
        home.display()
    );
    let Some(from) = bundled_resources
        .and_then(Path::parent)
        .map(|install| install.join("shaderpacks"))
        .filter(|dir| dir.is_dir())
    else {
        // Debug: log why we bailed
        let install = bundled_resources.and_then(Path::parent);
        let sp = install.map(|i| i.join("shaderpacks"));
        log::warn!(
            "shader packs: no source dir (bundled_resources={:?}, install={:?}, shaderpacks={:?}, is_dir={})",
            bundled_resources,
            install,
            sp,
            sp.as_ref().map(|p| p.is_dir()).unwrap_or(false),
        );
        return;
    };
    log::info!("shader packs: copying from {}", from.display());
    let to = home.join("shaderpacks");
    let entries = match std::fs::read_dir(&from) {
        Ok(e) => e,
        Err(e) => {
            log::warn!("shader packs: cannot read {}: {e}", from.display());
            return;
        }
    };
    for entry in entries.flatten() {
        let src = entry.path();
        let Some(name) = src.file_name() else {
            continue;
        };
        let dst = to.join(name);
        if dst.exists() {
            continue;
        }
        match copy_tree(&src, &dst) {
            Ok(()) => log::info!("Horizon: installed shader pack {}", name.to_string_lossy()),
            Err(e) => log::warn!("shader packs: {}: {e}", src.display()),
        }
    }
}

/// Copies a file, or a folder and everything under it (the UWP `std` has no recursive copy).
fn copy_tree(from: &Path, to: &Path) -> std::io::Result<()> {
    if from.is_dir() {
        std::fs::create_dir_all(to)?;
        for entry in std::fs::read_dir(from)? {
            let entry = entry?;
            copy_tree(&entry.path(), &to.join(entry.file_name()))?;
        }
        Ok(())
    } else {
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::copy(from, to).map(|_| ())
    }
}

/// Writes a panic straight into `LocalState\panic.log`, past the buffered log.
///
/// The UWP std is built with `-Z build-std=std,panic_abort` (no unwinding tables on this tier-3
/// target), so a panic aborts and the process is gone the moment this hook returns. The game's
/// logger hands records to a writer thread, so anything it queued for the panic itself is lost;
/// this file is written and flushed here, before the abort.
fn install_direct_panic_log(home: &Path) {
    let path = home.join("panic.log");
    std::panic::set_hook(Box::new(move |info| {
        use std::io::Write as _;

        let location = info
            .location()
            .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
            .unwrap_or_else(|| "<unknown location>".to_string());
        let message = if let Some(text) = info.payload().downcast_ref::<&str>() {
            (*text).to_string()
        } else if let Some(text) = info.payload().downcast_ref::<String>() {
            text.clone()
        } else {
            "<non-string panic payload>".to_string()
        };
        let text = format!(
            "panic at {location}: {message}\nthread: {}\nbacktrace:\n{}\n",
            std::thread::current().name().unwrap_or("<unnamed>"),
            std::backtrace::Backtrace::force_capture()
        );
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
        {
            let _ = file.write_all(text.as_bytes());
            let _ = file.flush();
        }
    }));
}

/// Registers the active UWP `CoreWindow` (`IUnknown*` ABI pointer) before starting the game loop.
#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_init_window(
    core_window: *mut c_void,
    width: u32,
    height: u32,
    scale_factor: f64,
) {
    if let Some(ptr) = NonNull::new(core_window) {
        // SAFETY: `core_window` is kept alive by the C++/WinRT `CoreWindow` on the UI thread.
        unsafe { set_core_window(ptr, width, height, scale_factor) };
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_resize(width: u32, height: u32, scale_factor: f64) {
    push_event(UwpEvent::Resized {
        width,
        height,
        scale_factor,
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_focus(focused: bool) {
    push_event(UwpEvent::Focused(focused));
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_suspend() {
    UWP_BACKGROUND.store(true, std::sync::atomic::Ordering::Relaxed);
    // Motors off and the held buttons let go: the pad is read afresh on resume.
    xbox_input::reset();
    push_event(UwpEvent::Suspended);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_resume() {
    UWP_BACKGROUND.store(false, std::sync::atomic::Ordering::Relaxed);
    push_event(UwpEvent::Resumed);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_close() {
    push_event(UwpEvent::CloseRequested);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_key(virtual_key: u32, pressed: bool, repeat: bool) {
    push_event(UwpEvent::Key {
        virtual_key,
        pressed,
        repeat,
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_char(codepoint: u32) {
    if let Some(ch) = char::from_u32(codepoint) {
        push_event(UwpEvent::Character(ch));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_move(x: f64, y: f64) {
    push_event(UwpEvent::PointerMoved { x, y });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_button(button: u8, pressed: bool) {
    push_event(UwpEvent::PointerButton { button, pressed });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_push_pointer_wheel(delta_x: f32, delta_y: f32) {
    push_event(UwpEvent::PointerWheel { delta_x, delta_y });
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_update_gamepad(reading: XboxGamepadReading) {
    xbox_input::update_reading(reading);
}

#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_register_rumble_cb(cb: extern "C" fn(f32, f32, f32, f32)) {
    xbox_input::register_rumble_callback(cb);
}

/// Entry point invoked on the Rust game thread by the C++/WinRT UWP shell.
#[unsafe(no_mangle)]
pub extern "C" fn horizon_xbox_main(
    home_utf8: *const c_char,
    bundled_resources_utf8: *const c_char,
) {
    std::hint::black_box(&MOD_API_LEVEL);

    let home = cstr_to_path(home_utf8).unwrap_or_else(|| PathBuf::from("."));
    let _ = std::fs::create_dir_all(&home);
    let explicit_res = cstr_to_path(bundled_resources_utf8);
    let resources = resolve_resources(explicit_res.as_deref(), &home);

    // SAFETY: called once on the game thread before spawning Horizon workers.
    unsafe {
        std::env::set_var("HORIZON_HOME", &home);
        std::env::set_var("HORIZON_RESOURCES", &resources);
        std::env::set_var("HOME", &home);
        std::env::set_var("HORIZON_GRAPHICS_API", "dx12");
        std::env::set_var("HORIZON_CACHE", home.join("horizon-cache"));
        std::env::set_var("TMPDIR", home.join("tmp"));
        // The workers and the game's own threads start with Rust's 2 MB default otherwise, and the
        // console's graphics driver overruns a small stack (see the vcxproj's /STACK).
        // Xbox Series S: 64 MB minimum stack for all threads (graphics driver + worker threads)
        std::env::set_var("RUST_MIN_STACK", (64 * 1024 * 1024).to_string());
        // Ensure horizon-threads worker pool also uses large stacks
        std::env::set_var("HORIZON_WORKER_STACK", (64 * 1024 * 1024).to_string());
        // A/B switch for the dx12 keepalive thread: a `no-keepalive` file in LocalState
        // disables it (HORIZON_GPU_KEEPALIVE=0).
        if home.join("no-keepalive").exists() {
            std::env::set_var("HORIZON_GPU_KEEPALIVE", "0");
        }
        // `boot-trace`: every startup step appends its name to LocalState\boot-trace.txt
        // (flushed before it runs), so a start that stalls names the step it never got past
        // while the game's log stays buffered (a stuck thread holds the log's lock).
        // `frame-watchdog`: a loading screen whose frame never presents (the console's first
        // Present can stall) ends the start after this many seconds instead of freezing.
        if home.join("frame-watchdog").exists() {
            std::env::set_var("HORIZON_FRAME_WATCHDOG", "25");
        }
        if home.join("boot-trace").exists() {
            std::env::set_var("HORIZON_BOOT_TRACE", home.join("boot-trace.txt"));
            let _ = std::fs::write(home.join("boot-trace.txt"), b"start");
        }
        // `present-queue-own`: the swapchain's Present runs on a second direct queue with no
        // submissions (the render queue keeps the frames), to test the console's first-frame
        // wait whose Present returned but whose frame never showed.
        if home.join("present-queue-own").exists() {
            std::env::set_var("HORIZON_DX12_PRESENT_QUEUE", "own");
        }
        // `first-frame-wait`: the console's first Present returns but its frame never shows. This
        // makes the start wait for the device's first frame and log how long it took, to tell a
        // still-drawing frame from a frame the display never took.
        if home.join("first-frame-wait").exists() {
            std::env::set_var("HORIZON_FIRST_FRAME_WAIT", "1");
        }
        // `submit-trace`: the start's steps to its first present, each on disk at once, in
        // LocalState\submit-trace.txt (the log can lose the last lines a hanging frame wrote).
        // `sdr-title`: HDR output off, whatever the display offers. The loading screen's renderer
        // is made with HDR off alone (`Graphics::default`), yet `hdr::output` picks HDR10 PQ from
        // what the display offers (`HORIZON_HDR_OUTPUT=pq|scrgb` only restricted that pick; a name
        // it doesn't know means none), so the start's first frames present to an HDR10 swapchain
        // even with `hdr:false` set. `none` is not one of the names: no HDR output at all.
        if home.join("sdr-title").exists() {
            std::env::set_var("HORIZON_HDR_OUTPUT", "none");
        }
        if home.join("submit-trace").exists() {
            std::env::set_var("HORIZON_SUBMIT_TRACE", home.join("submit-trace.txt"));
            let _ = std::fs::write(home.join("submit-trace.txt"), b"start\n");
        }
    }

    let _ = std::env::set_current_dir(&home);
    for dir in ["saves", "resourcepacks", "mods", "shaderpacks", "tmp"] {
        let _ = std::fs::create_dir_all(home.join(dir));
    }

    logging::init(&home, "Render thread");
    log::info!(
        "Horizon {} (Xbox Series S UWP) home={} resources={}",
        crash::version(),
        home.display(),
        resources.display()
    );
    log::info!(
        "Horizon: working directory {} player dir {}",
        std::env::current_dir().map(|p| p.display().to_string()).unwrap_or_default(),
        logging::player_dir().display()
    );

    // The shader packs the .msix ships (Horizon's own) become the player's, once: a pack already
    // in LocalState\shaderpacks is left as it is, so their own edits and downloads win. They then
    // list in Options > Horizon Settings > Shader Packs like any other.
    // After logging::init so the seeding's log lines reach the file.
    seed_shader_packs(&home, explicit_res.as_deref());

    // Switches the Device Portal can make. It can create and delete folders in `LocalState` but not
    // write files, so each switch is a folder: `startup-trace` writes the start's timeline
    // (`tools/startup_trace.py` reads it, Perfetto opens it), `spikes` logs every frame slower than
    // 20 ms. Each costs one check here and nothing after.
    let trace = home.join("startup-trace").is_dir();
    let spikes = home.join("spikes").is_dir();
    if trace || spikes {
        // SAFETY: the game's threads start below, in `game::run_with`.
        unsafe {
            if trace {
                std::env::set_var("HORIZON_STARTUP_TRACE", home.join("startup-trace.json"));
            }
            if spikes {
                std::env::set_var("HORIZON_SPIKES", "20");
            }
        }
        if trace {
            log::info!("Horizon: startup trace on (startup-trace.json)");
        }
        if spikes {
            log::info!("Horizon: spikes on (frames slower than 20 ms)");
        }
    }

    install_direct_panic_log(&home);
    crash::install(home.clone(), "client");
    // The start's timeline, when the `startup-trace` switch above asked for it: the desktop entry
    // point does this too (`entry.rs`), and the Xbox one has its own way in.
    horizon_client::spans::startup::init(std::time::Instant::now());

    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(game::run_with)) {
        Ok(Ok(())) => log::info!("Horizon Xbox exited cleanly"),
        Ok(Err(error)) => {
            log::error!("Horizon Xbox error: {error}");
            crash::report_error(&home, "client", &*error);
        }
        Err(_) => log::error!("Horizon Xbox: game thread panicked"),
    }
    logging::flush();
}
