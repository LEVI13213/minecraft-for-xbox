//! When the options screens' changes reach the engine.
//!
//! A press reports a change of its own, and a slider dragged across its track
//! reports one per frame (`options_ui::Event::Changed` / `Event::SliderDrag`).
//! Each used to run the whole apply at once, so a drag meshed the world again,
//! rebuilt the renderer and wrote `options.txt` dozens of times a second, which
//! stalls the frame and can take the graphics device down with it. The changes
//! a frame made are collected here and applied once, and the work that rebuilds
//! the world waits until they have settled: the world is meshed again when the
//! thumb stops, not under it.
use std::time::{Duration, Instant};

/// How long the changes must stop before the world is meshed again.
pub(super) const SETTLE: Duration = Duration::from_millis(200);
/// The longest a rebuild waits while the changes keep coming, so a setting a
/// frame keeps changing still reaches the world.
pub(super) const MAX_WAIT: Duration = Duration::from_millis(1000);

/// The changes the options screens made, waiting to be applied.
#[derive(Default)]
pub(super) struct SettingsApply {
    /// A change arrived since the last apply.
    pending: bool,
    /// The world's meshes are stale: a reloading setting changed.
    reload: bool,
    /// When the first and last change of the current burst arrived.
    first: Option<Instant>,
    last: Option<Instant>,
}

impl SettingsApply {
    /// A change arrived (`Event::Changed` or `Event::SliderDrag`).
    pub(super) fn changed(&mut self, now: Instant) {
        self.pending = true;
        self.first.get_or_insert(now);
        self.last = Some(now);
    }

    /// A setting that meshes the world again changed (`Game::apply_settings`).
    pub(super) fn world_changed(&mut self, now: Instant) {
        self.reload = true;
        self.first.get_or_insert(now);
        self.last = Some(now);
    }

    /// Whether a frame's collected changes are ready: taken once.
    pub(super) fn take_pending(&mut self) -> bool {
        std::mem::take(&mut self.pending)
    }

    /// Whether the world's meshes may be rebuilt now: the changes settled, or
    /// waited long enough. Taken once.
    pub(super) fn take_reload(&mut self, now: Instant) -> bool {
        if !self.reload {
            return false;
        }
        let settled = self.last.is_none_or(|t| now.duration_since(t) >= SETTLE);
        let waited = self.first.is_none_or(|t| now.duration_since(t) >= MAX_WAIT);
        if !(settled || waited) {
            return false;
        }
        self.reload = false;
        self.first = None;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_frames_changes_are_one_apply() {
        let mut apply = SettingsApply::default();
        let now = Instant::now();
        apply.changed(now);
        apply.changed(now);
        apply.changed(now);
        assert!(apply.take_pending(), "the frame's changes apply once");
        assert!(!apply.take_pending(), "and only once");
    }

    #[test]
    fn the_world_waits_for_a_drag_to_settle() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        // A drag: a change every frame for a while.
        for ms in 0..600 {
            apply.world_changed(start + Duration::from_millis(ms));
        }
        let under = start + Duration::from_millis(700);
        assert!(
            !apply.take_reload(under),
            "the world is not meshed again under the thumb"
        );
        let settled = start + Duration::from_millis(600 + 200);
        assert!(apply.take_reload(settled), "it is once the drag stops");
        assert!(!apply.take_reload(settled), "and only once");
    }

    #[test]
    fn a_setting_that_keeps_changing_still_reaches_the_world() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        // Nothing ever settles, but the wait runs out.
        for ms in 0..2000 {
            apply.world_changed(start + Duration::from_millis(ms));
        }
        let now = start + Duration::from_millis(1999);
        assert!(apply.take_reload(now), "the rebuild is not put off forever");
    }

    #[test]
    fn another_change_holds_a_waiting_rebuild_back() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        apply.world_changed(start);
        // A second setting changes just before it would settle.
        apply.changed(start + Duration::from_millis(190));
        assert!(
            !apply.take_reload(start + Duration::from_millis(210)),
            "the rebuild waits for the newer change too"
        );
        assert!(apply.take_reload(start + Duration::from_millis(390)));
    }
}
