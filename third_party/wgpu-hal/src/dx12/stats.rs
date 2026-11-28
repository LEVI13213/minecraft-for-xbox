//! Horizon: what the start spent inside the DX12 driver, in nanoseconds.
//!
//! The start's pipelines are its longest step on the console - about twenty seconds before the
//! title screen, with the compiled shaders already on disk (see [`super::disk_cache`]). What that
//! time is spent in decides what can be done about it: the driver's own pipeline state creation
//! (`ID3D12Device::CreateGraphicsPipelineState`, which compiles the shader for the GPU) is what a
//! pipeline library or a second thread would help with, while everything outside these counters is
//! the CPU work around it (naga's translation, the layout and texture setup), which needs
//! something else. The application reads [`totals`] and logs it.
//!
//! Off unless the application asks ([`reset`]), so a game that never reads it pays nothing but a
//! relaxed store per call.

use core::sync::atomic::{AtomicU64, Ordering};

static ON: AtomicU64 = AtomicU64::new(0);
static SHADER_MODULE_NANOS: AtomicU64 = AtomicU64::new(0);
static SHADER_MODULE_CALLS: AtomicU64 = AtomicU64::new(0);
static PIPELINE_STATE_NANOS: AtomicU64 = AtomicU64::new(0);
static PIPELINE_STATE_CALLS: AtomicU64 = AtomicU64::new(0);
static PIPELINE_NANOS: AtomicU64 = AtomicU64::new(0);
static PIPELINE_CALLS: AtomicU64 = AtomicU64::new(0);

/// Count from here on: the application calls this before the start's pipelines are built.
pub fn reset() {
    for counter in [
        &SHADER_MODULE_NANOS,
        &SHADER_MODULE_CALLS,
        &PIPELINE_STATE_NANOS,
        &PIPELINE_STATE_CALLS,
        &PIPELINE_NANOS,
        &PIPELINE_CALLS,
    ] {
        counter.store(0, Ordering::Relaxed);
    }
    ON.store(1, Ordering::Relaxed);
}

#[inline]
fn on() -> bool {
    ON.load(Ordering::Relaxed) != 0
}

/// A call being timed, added to `counter` (and `calls`) when it ends.
pub(super) struct Timer {
    started: Option<std::time::Instant>,
    nanos: &'static AtomicU64,
    calls: &'static AtomicU64,
}
impl Timer {
    #[inline]
    pub(super) fn new(nanos: &'static AtomicU64, calls: &'static AtomicU64) -> Self {
        Self {
            started: on().then(std::time::Instant::now),
            nanos,
            calls,
        }
    }
}
impl Drop for Timer {
    #[inline]
    fn drop(&mut self) {
        let Some(started) = self.started else { return };
        self.nanos
            .fetch_add(started.elapsed().as_nanos() as u64, Ordering::Relaxed);
        self.calls.fetch_add(1, Ordering::Relaxed);
    }
}

/// A shader module handed to the driver (what is left of it once the compiled shaders are on
/// disk: the driver's own work).
pub(super) fn time_shader_module() -> Timer {
    Timer::new(&SHADER_MODULE_NANOS, &SHADER_MODULE_CALLS)
}
/// One `CreateGraphicsPipelineState`/`CreateComputePipelineState` call: the driver compiling the
/// pipeline for the GPU.
pub(super) fn time_pipeline_state() -> Timer {
    Timer::new(&PIPELINE_STATE_NANOS, &PIPELINE_STATE_CALLS)
}
/// A whole pipeline creation, the pipeline state call included.
pub(super) fn time_pipeline() -> Timer {
    Timer::new(&PIPELINE_NANOS, &PIPELINE_CALLS)
}

/// What was counted since [`reset`]: `(shader module calls, ns, pipeline calls, ns, pipeline
/// state calls, ns)`, in milliseconds.
pub fn totals() -> (u64, u64, u64, u64, u64, u64) {
    let ms = |counter: &AtomicU64| counter.load(Ordering::Relaxed) / 1_000_000;
    (
        SHADER_MODULE_CALLS.load(Ordering::Relaxed),
        ms(&SHADER_MODULE_NANOS),
        PIPELINE_CALLS.load(Ordering::Relaxed),
        ms(&PIPELINE_NANOS),
        PIPELINE_STATE_CALLS.load(Ordering::Relaxed),
        ms(&PIPELINE_STATE_NANOS),
    )
}
