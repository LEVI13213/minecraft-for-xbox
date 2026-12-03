//! A watchdog for the loading screen on the console: a frame whose Present never returns leaves
//! the game alive but frozen, with no crash and nothing in its log after "presenting the first
//! frame". `HORIZON_FRAME_WATCHDOG` (seconds, the `frame-watchdog` switch folder on Xbox) makes
//! a thread end the process when no frame was presented for that long, after naming the renderer
//! step last reached in the log and the boot trace — the start then fails visibly instead of
//! sitting on the loading screen.
use std::{
    sync::atomic::{AtomicU64, Ordering},
    time::{Duration, Instant},
};

static LAST_FRAME: AtomicU64 = AtomicU64::new(0);

/// `HORIZON_FRAME_TRACE` (the `frame-trace` switch file): a path where the start writes what
/// its frames did — presented, below — step by step, so a frame that dies inside the driver
/// names the call it died in without going through the log (`logging::flush` may not reach).
static FRAME_TRACE: std::sync::OnceLock<Option<std::path::PathBuf>> = std::sync::OnceLock::new();

fn frame_trace() -> Option<&'static std::path::Path> {
    FRAME_TRACE
        .get_or_init(|| std::env::var_os("HORIZON_FRAME_TRACE").map(Into::into))
        .as_deref()
}

/// Set once the start's first frame is through: the trace covers the start, and a frame 60
/// seconds in has no need of a file write (`trace` returns at once after this).
static TRACED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// The start's first frame is through: the per-frame trace writes stop (the trace file keeps
/// the start's timeline; nothing after it opens it again).
pub fn trace_done() {
    TRACED.store(true, Ordering::Release);
}

/// A step of a frame, on disk at once (`frame_trace`); nothing without it, and nothing after
/// the start's first frame ([`trace_done`]).
pub fn trace(step: &str) {
    use std::io::Write as _;
    if TRACED.load(Ordering::Acquire) {
        return;
    }
    let Some(path) = frame_trace() else {
        return;
    };
    let Ok(mut file) = std::fs::OpenOptions::new().append(true).create(true).open(path) else {
        return;
    };
    let millis = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or_default();
    let _ = writeln!(file, "{millis} {step}");
    let _ = file.flush();
}

/// A renderer step of the start, in `HORIZON_SUBMIT_TRACE`'s file (`submit-trace`); nothing
/// without it.
pub fn submit_trace_step(step: &str) {
    use std::io::Write as _;
    let Some(path) = std::env::var_os("HORIZON_SUBMIT_TRACE").map(std::path::PathBuf::from) else {
        return;
    };
    let Ok(mut file) = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(path)
    else {
        return;
    };
    let _ = writeln!(file, "render {step}");
    let _ = file.flush();
}

/// Ends the process with the frame trace as its sign, when one is on: the start's first frame
/// can die inside the driver (no panic, no report), and the console keeps the frozen window.
pub fn exit_with_frames() {
    super::paint_boot_status();
    std::process::exit(4);
}

/// `gfx-crash.txt` (`HORIZON_FRAME_TRACE` only): the frame trace, and the log's last lines —
/// read from memory, not the log file (`logging::flush` may never reach it).
pub fn write_crash_report() {
    let Some(path) = frame_trace() else {
        return;
    };
    let mut text = String::from("Horizon: the frames stopped here\n\n");
    if let Ok(trace) = std::fs::read_to_string(path) {
        text.push_str(&trace);
    }
    text.push_str("\nlog:\n");
    for line in super::recent_lines_text() {
        text.push_str(&line);
        text.push('\n');
    }
    std::fs::write(super::gfx_crash_marker(), text).ok();
    // The boot screen says it too, until the game draws over it.
    super::paint_boot_status();
}

/// Called by the renderer after every presented frame: the start's and the game's, so the
/// frame watchdog (`start`) sees the frames the game draws.
pub fn frame_presented() {
    static ORIGIN: std::sync::OnceLock<Instant> = std::sync::OnceLock::new();
    let origin = *ORIGIN.get_or_init(Instant::now);
    let millis = origin.elapsed().as_millis() as u64;
    LAST_FRAME.store(millis.saturating_add(1), Ordering::Release);
}

/// Starts the watchdog when `HORIZON_FRAME_WATCHDOG` names a timeout in seconds (0 or unset:
/// none). `boot_trace` is the file `startup_step` writes when `HORIZON_BOOT_TRACE` names it.
pub fn start(boot_trace: Option<std::path::PathBuf>) {
    let Some(secs) = std::env::var("HORIZON_FRAME_WATCHDOG")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
        .filter(|s| *s > 0)
    else {
        return;
    };
    std::thread::Builder::new()
        .name("frame-watchdog".into())
        .spawn(move || {
            let limit = Duration::from_secs(secs);
            let mut last = 0u64;
            let mut quiet_since = Instant::now();
            loop {
                std::thread::sleep(Duration::from_secs(1));
                let now = LAST_FRAME.load(Ordering::Acquire);
                if now != last {
                    last = now;
                    quiet_since = Instant::now();
                } else if quiet_since.elapsed() > limit {
                    log::error!(
                        "Horizon: no frame presented for {} s; the renderer is stuck, leaving",
                        quiet_since.elapsed().as_secs()
                    );
                    if let Some(path) = &boot_trace {
                        if let Ok(text) = std::fs::read_to_string(path) {
                            let tail: Vec<&str> = text.lines().rev().take(6).collect();
                            log::error!("Horizon: boot trace tail: {:?}", tail);
                        }
                    }
                    log::logger().flush();
                    std::process::exit(3);
                }
            }
        })
        .ok();
}
