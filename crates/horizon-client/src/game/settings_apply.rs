//! When the options screens' changes reach the engine.
//!
//! A press reports a change of its own, and a slider dragged across its track
//! reports one per frame (`options_ui::Event::Changed` / `Event::SliderDrag`).
//! Each used to run the whole apply at once, so a drag meshed the world again,
//! rebuilt the renderer and wrote `options.txt` dozens of times a second, which
//! stalls the frame and can take the graphics device down with it.
//!
//! The changes are now handled in three tiers, cheapest first:
//!
//! * the settings themselves are handed to the engine **once a frame**
//!   ([`take_pending`]), so a drag previews live without one apply per event;
//! * `options.txt` is written **once the changes settle** ([`take_save`]), so a
//!   drag is one synchronous write, not one a frame;
//! * the world is meshed again **once the changes settle** ([`take_reload`]),
//!   so a drag meshes it once the thumb stops, not under it.
//!
//! Each tier keeps its own settle timer: a volume drag does not hold a waiting
//! world rebuild back, and a reloading setting does not delay a save. Neither
//! deferred tier has a ceiling: a value that keeps changing (a held slider, an
//! autotune) is applied when it stops, never mid-change. A mid-change rebuild
//! is exactly what a console with a ~1 GB cap must not do — the old and the new
//! meshes would live side by side and the title would be killed for memory.
use std::time::{Duration, Instant};

/// How long the changes must stop before the deferred work runs.
pub(super) const SETTLE: Duration = Duration::from_millis(200);

/// Whether a settle timer of `last` has run out by `now`: never touched, or
/// quiet for [`SETTLE`].
fn settled(last: Option<Instant>, now: Instant) -> bool {
    last.is_none_or(|t| now.duration_since(t) >= SETTLE)
}

/// The changes the options screens made, waiting to be applied.
#[derive(Default)]
pub(super) struct SettingsApply {
    /// A change arrived since the last apply.
    pending: bool,
    /// `options.txt` is stale: a change arrived since the last save.
    save: bool,
    /// When the last change arrived (the save's settle timer).
    save_last: Option<Instant>,
    /// The world's meshes are stale: a reloading setting changed.
    reload: bool,
    /// When the last reloading change arrived (the rebuild's settle timer).
    reload_last: Option<Instant>,
}

impl SettingsApply {
    /// A change arrived (`Event::Changed` or `Event::SliderDrag`).
    pub(super) fn changed(&mut self, now: Instant) {
        self.pending = true;
        self.save = true;
        self.save_last = Some(now);
    }

    /// A setting that meshes the world again changed (`Game::apply_settings`).
    /// The apply that found it already marked the save.
    pub(super) fn world_changed(&mut self, now: Instant) {
        self.reload = true;
        self.reload_last = Some(now);
    }

    /// Whether a frame's collected changes are ready to be applied: taken once.
    pub(super) fn take_pending(&mut self) -> bool {
        std::mem::take(&mut self.pending)
    }

    /// Whether `options.txt` may be written now: the changes settled. Taken once.
    pub(super) fn take_save(&mut self, now: Instant) -> bool {
        if !self.save || !settled(self.save_last, now) {
            return false;
        }
        self.save = false;
        self.save_last = None;
        true
    }

    /// Whether the world's meshes may be rebuilt now: the changes settled. Taken once.
    pub(super) fn take_reload(&mut self, now: Instant) -> bool {
        if !self.reload || !settled(self.reload_last, now) {
            return false;
        }
        self.reload = false;
        self.reload_last = None;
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
        // No new input: nothing is applied again, however many frames go by.
        assert!(!apply.take_pending());
        assert!(!apply.take_pending());
    }

    #[test]
    fn the_world_waits_for_a_drag_to_settle() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        // A drag: a change every frame for a while.
        for ms in 0..600 {
            apply.changed(start + Duration::from_millis(ms));
            apply.world_changed(start + Duration::from_millis(ms));
            apply.take_pending();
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
    fn a_save_waits_for_the_drag_to_settle_too() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        for ms in 0..600 {
            apply.changed(start + Duration::from_millis(ms));
        }
        assert!(
            !apply.take_save(start + Duration::from_millis(700)),
            "a drag is not one write a frame"
        );
        assert!(apply.take_save(start + Duration::from_millis(600 + 200)));
        assert!(!apply.take_save(start + Duration::from_millis(900)), "one write");
    }

    #[test]
    fn a_reloading_setting_alone_still_rebuilds() {
        // A preset or a mod sync changes a reloading setting without a plain
        // change of its own: the rebuild must still come.
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        apply.world_changed(start);
        assert!(!apply.take_reload(start + Duration::from_millis(100)));
        assert!(apply.take_reload(start + Duration::from_millis(200)));
    }

    #[test]
    fn a_settled_setting_is_not_applied_twice() {
        // The apply of a reloading change must not re-arm the rebuild: the
        // world is meshed once and `options.txt` written once, not every frame
        // the same value stays set.
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        apply.changed(start);
        assert!(apply.take_pending());
        apply.world_changed(start);
        assert!(apply.take_reload(start + Duration::from_millis(200)));
        assert!(apply.take_save(start + Duration::from_millis(200)));
        assert!(!apply.take_reload(start + Duration::from_millis(400)));
        assert!(!apply.take_save(start + Duration::from_millis(400)));
    }

    #[test]
    fn another_change_holds_a_waiting_rebuild_back() {
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        apply.world_changed(start);
        // A second reloading change just before it would settle.
        apply.world_changed(start + Duration::from_millis(190));
        assert!(
            !apply.take_reload(start + Duration::from_millis(210)),
            "the rebuild waits for the newer change too"
        );
        assert!(apply.take_reload(start + Duration::from_millis(390)));
    }

    #[test]
    fn a_save_does_not_hold_a_world_rebuild_back() {
        // The save and the rebuild keep their own timers: a change that does
        // not touch the world (a volume) delays neither the other's work.
        let mut apply = SettingsApply::default();
        let start = Instant::now();
        apply.world_changed(start);
        apply.changed(start + Duration::from_millis(150)); // a later, unrelated change
        assert!(apply.take_reload(start + Duration::from_millis(200)), "the rebuild is due");
    }
}
