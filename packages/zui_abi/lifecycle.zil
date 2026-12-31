// ZUI Shared ABI: LayoutEnv (single-deduction occlusion, v0.6.2 §4.5),
// GM Rule #1 PopupAnchor (parent-surface relative, zero global screen coords),
// PassAuthority (§6.1), and HostCapabilities negotiation (§0.4).

import geom;

pub enum TextDirection {
    Ltr,
    Rtl,
}

pub enum ReducedMotion {
    Standard,
    Reduced,
}

pub enum HighContrast {
    Standard,
    Forced,
}

pub enum OcclusionKind {
    SystemBar,
    DockedKeyboard,
    FloatingKeyboard,
    SplitKeyboard,
    Hinge,
    Custom,
}

pub struct OcclusionRect {
    pub rect: geom.RectF,
    pub kind: OcclusionKind,
}

// Immutable per-viewport environment snapshot (v0.6.2 §4.5).
// Consumed safe insets are tracked explicitly so a viewport never deducts the same bar twice.
pub struct LayoutEnv {
    pub viewport: geom.RectF,
    pub scale: f64,
    pub text_scale: f64,
    pub root_font_px: f64,
    pub direction: TextDirection,
    pub reduced_motion: ReducedMotion,
    pub high_contrast: HighContrast,
    pub safe_insets: geom.EdgeInsetsF,
    pub consumed_insets: geom.EdgeInsetsF,
    pub occlusions: Vec<OcclusionRect>,
    pub rev: u64,
}

impl LayoutEnv {
    pub fn desktop(width: f64, height: f64, scale: f64, rev: u64) -> LayoutEnv {
        return LayoutEnv {
            viewport: geom.RectF.new(0.0, 0.0, width, height),
            scale: if scale > 0.0 { scale } else { 1.0 },
            text_scale: 1.0,
            root_font_px: 16.0,
            direction: TextDirection.Ltr,
            reduced_motion: ReducedMotion.Standard,
            high_contrast: HighContrast.Standard,
            safe_insets: geom.EdgeInsetsF.zero(),
            consumed_insets: geom.EdgeInsetsF.zero(),
            occlusions: Vec.new(),
            rev: rev,
        };
    }

    pub fn remaining_safe_insets(self^) -> geom.EdgeInsetsF {
        return self.safe_insets.subtract_clamped(self.consumed_insets);
    }

    // Computes available content rectangle applying remaining safe insets and docked bottom keyboard
    // WITHOUT double-deducting system bar overlap (v0.6.2 §4.5 exact rule:
    // H=800, safe_bottom=34, docked_kbd=300 containing the 34 -> available height = 500).
    pub fn available_content_rect(self^) -> geom.RectF {
        let rem = self.remaining_safe_insets();
        var top = self.viewport.y + rem.top;
        var left = self.viewport.x + rem.left;
        var right = self.viewport.right() - rem.right;
        var bottom = self.viewport.bottom() - rem.bottom;

        var i: i64 = 0;
        let n = self.occlusions.len();
        while i < n {
            let occ = self.occlusions.as_slice()[i];
            occ.kind match {
                OcclusionKind.DockedKeyboard => {
                    // Only shrink bottom to the docked keyboard's top edge if it intrudes further than safe_insets.bottom.
                    if occ.rect.y < bottom && occ.rect.bottom() >= self.viewport.bottom() - 1.0 {
                        bottom = geom.f64_max(top, occ.rect.y);
                    }
                }
                _ => {}
            };
            i += 1;
        }
        return geom.RectF.from_ltrb(left, top, right, bottom);
    }

    pub fn clone_with_consumed(self^, extra: geom.EdgeInsetsF) -> LayoutEnv {
        var copy_occ: Vec<OcclusionRect> = Vec.new();
        var i: i64 = 0;
        let s = self.occlusions.as_slice();
        while i < s.len() {
            copy_occ.push(s[i]);
            i += 1;
        }
        return LayoutEnv {
            viewport: self.viewport,
            scale: self.scale,
            text_scale: self.text_scale,
            root_font_px: self.root_font_px,
            direction: self.direction,
            reduced_motion: self.reduced_motion,
            high_contrast: self.high_contrast,
            safe_insets: self.safe_insets,
            consumed_insets: self.consumed_insets.add(extra),
            occlusions: copy_occ,
            rev: self.rev,
        };
    }

    // Check if an interactive rect (e.g., active text caret) is covered by any floating/split/docked occlusion.
    pub fn is_rect_occluded(self^, target: geom.RectF) -> bool {
        var i: i64 = 0;
        let s = self.occlusions.as_slice();
        while i < s.len() {
            if !target.intersect(s[i].rect).is_empty() {
                return true;
            }
            i += 1;
        }
        return false;
    }
}

// GM Rule #1: Parent-surface-relative PopupAnchor (NEVER screen global coordinates).
pub enum PopupMode {
    InSurfaceOverlay,
    HostPositionedSubsurface,
}

pub enum PopupEdge {
    Bottom,
    Top,
    Left,
    Right,
}

pub enum PopupAlign {
    Start,
    Center,
    End,
}

pub enum PopupFallback {
    Flip,
    Slide,
    Resize,
    FlipThenSlide,
}

pub struct PopupAnchor {
    pub anchor_rect_in_parent: geom.RectF,
    pub preferred_edge: PopupEdge,
    pub align: PopupAlign,
    pub fallback: PopupFallback,
    pub offset_x: f64,
    pub offset_y: f64,
}

impl PopupAnchor {
    pub fn below(anchor_rect: geom.RectF) -> PopupAnchor {
        return PopupAnchor {
            anchor_rect_in_parent: anchor_rect,
            preferred_edge: PopupEdge.Bottom,
            align: PopupAlign.Start,
            fallback: PopupFallback.FlipThenSlide,
            offset_x: 0.0,
            offset_y: 4.0,
        };
    }
}

// GPU recording authority granted by host (v0.6.2 §6.1).
pub enum PassAuthority {
    BorrowedPass,
    PrepassAllowed,
    FullFrameGraph,
}

// Explicit per-host capability advertisement (§0.4).
pub struct HostCapabilities {
    pub has_window: bool,
    pub has_clipboard_async: bool,
    pub has_file_pick_async: bool,
    pub has_dnd_async: bool,
    pub has_ime: bool,
    pub has_a11y: bool,
    pub has_system_fonts: bool,
    pub popup_mode: PopupMode,
    pub pass_authority: PassAuthority,
    pub can_hover_mouse: bool,
    pub supports_touch: bool,
    pub supports_gpu: bool,
}

impl HostCapabilities {
    pub fn headless() -> HostCapabilities {
        return HostCapabilities {
            has_window: false,
            has_clipboard_async: false,
            has_file_pick_async: false,
            has_dnd_async: false,
            has_ime: false,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.InSurfaceOverlay,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: false,
        };
    }

    pub fn desktop_wayland() -> HostCapabilities {
        return HostCapabilities {
            has_window: true,
            has_clipboard_async: true,
            has_file_pick_async: true,
            has_dnd_async: true,
            has_ime: true,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.HostPositionedSubsurface,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: true,
        };
    }

    pub fn desktop_win32() -> HostCapabilities {
        return HostCapabilities {
            has_window: true,
            has_clipboard_async: true,
            has_file_pick_async: true,
            has_dnd_async: true,
            has_ime: true,
            has_a11y: true,
            has_system_fonts: true,
            popup_mode: PopupMode.HostPositionedSubsurface,
            pass_authority: PassAuthority.FullFrameGraph,
            can_hover_mouse: true,
            supports_touch: true,
            supports_gpu: true,
        };
    }

    pub fn game_hud_borrowed() -> HostCapabilities {
        return HostCapabilities {
            has_window: false,
            has_clipboard_async: false,
            has_file_pick_async: false,
            has_dnd_async: false,
            has_ime: false,
            has_a11y: true,
            has_system_fonts: false,
            popup_mode: PopupMode.InSurfaceOverlay,
            pass_authority: PassAuthority.BorrowedPass,
            can_hover_mouse: true,
            supports_touch: false,
            supports_gpu: true,
        };
    }
}
