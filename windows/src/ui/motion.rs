//! Motion, with Fluent's timing: things come in fast and settle, and leave quicker than they came.
//! All of it follows [`apply`], the component library's menus and dialogs included.

use crate::state::settings;
use gpui_kit::base::animation::cubic_bezier;
use gpui_kit::base::{ReduceMotionPreference, Transition, set_reduce_motion_preference};
use gpui_kit::*;
use std::time::{Duration, Instant};

/// Something small in its place: a mark, a cover, a line of lyrics.
pub const QUICK: Duration = Duration::from_millis(200);
/// A page, or a panel's new content.
pub const PAGE: Duration = Duration::from_millis(340);

/// The curve for what comes in. Gentler than Fluent's own, which is nearly there after a tenth of a
/// second and hardly seen.
pub fn settle(progress: f32) -> f32 {
    cubic_bezier(0.2, 0.7, 0.2, 1.)(progress.clamp(0., 1.))
}

/// How far something that began at `began` has come, from 0 to 1. Asks for the next frame until it's
/// there.
pub fn arriving(began: Instant, duration: Duration, window: &Window, cx: &App) -> f32 {
    let progress = began.elapsed().as_secs_f32() / duration.as_secs_f32();
    if progress >= 1. || cx.reduce_motion() {
        return 1.;
    }
    window.request_animation_frame();
    settle(progress)
}

/// The player page on its way up, or down again.
pub fn sheet(opening: bool) -> Transition {
    if opening { Transition::new(Duration::from_millis(480)).ease(settle) } else { Transition::new(Duration::from_millis(300)).ease(cubic_bezier(0.4, 0., 0.6, 1.)) }
}

/// Panes that change their size.
pub fn resize() -> Transition {
    Transition::new(Duration::from_millis(250)).ease(settle)
}

/// Follows the switch in the settings, whatever Windows' own is set to.
pub fn apply(cx: &mut App) {
    let preference = if settings(cx).animations { ReduceMotionPreference::Allow } else { ReduceMotionPreference::Reduce };
    set_reduce_motion_preference(preference, cx);
}
