//! Minimalist dark charcoal & light paper visual tokens for Letters, plus vector UI icons.

use rune::{Color, Icon};

#[derive(Clone, Copy, Debug)]
pub struct Palette {
    pub bg: Color,
    pub surface: Color,
    pub surface_subtle: Color,
    pub tab_active: Color,
    pub tab_hover: Color,
    pub tab_press: Color,
    pub border: Color,
    pub hairline: Color,
    pub text: Color,
    pub text_secondary: Color,
    pub text_muted: Color,
    pub placeholder: Color,
    pub accent: Color,
    pub caret: Color,
    pub selection: Color,
    pub dirty_dot: Color,
    pub find_match: Color,
    pub find_active: Color,
    pub find_active_ring: Color,
    pub button_hover: Color,
    pub button_press: Color,
    /// The × on a tab: quieter than other buttons, since it sits on the tab's own fill.
    pub tab_close_hover: Color,
    pub tab_close_press: Color,
    pub segment_track: Color,
    pub segment_active: Color,
    pub input_bg: Color,
    pub input_border: Color,
    pub shadow_sm: Color,
    pub shadow_lg: Color,
    pub scrollbar_rest: Color,
    pub scrollbar_hover: Color,
    pub danger_text: Color,
}

impl Palette {
    pub fn for_mode(dark: bool) -> Self {
        if dark {
            Self {
                bg: Color::srgb(0x1E1F22),
                surface: Color::srgb(0x25262B),
                surface_subtle: Color::srgb(0x222327),
                tab_active: Color::srgb(0x2E3036),
                tab_hover: Color::srgb(0x27282D),
                tab_press: Color::srgb(0x32343B),
                border: Color::srgb(0x383A42),
                hairline: Color::WHITE.alpha(0.06),
                text: Color::srgb(0xE8EAEE),
                text_secondary: Color::srgb(0x9A9EA7),
                text_muted: Color::srgb(0x757983),
                placeholder: Color::srgb(0x6D717A),
                accent: Color::srgb(0x4C8DFF),
                caret: Color::srgb(0x4C8DFF),
                selection: Color::srgb(0x4C8DFF).alpha(0.28),
                dirty_dot: Color::srgb(0x6B9FFF),
                find_match: Color::srgb(0xEAB308).alpha(0.24),
                find_active: Color::srgb(0xF59E0B).alpha(0.48),
                find_active_ring: Color::srgb(0xF59E0B),
                button_hover: Color::WHITE.alpha(0.07),
                button_press: Color::WHITE.alpha(0.12),
                tab_close_hover: Color::WHITE.alpha(0.035),
                tab_close_press: Color::WHITE.alpha(0.07),
                segment_track: Color::srgb(0x1B1C1F),
                segment_active: Color::srgb(0x32343C),
                input_bg: Color::srgb(0x1B1C1F),
                input_border: Color::srgb(0x383A42),
                shadow_sm: Color::BLACK.alpha(0.32),
                shadow_lg: Color::BLACK.alpha(0.45),
                scrollbar_rest: Color::WHITE.alpha(0.18),
                scrollbar_hover: Color::WHITE.alpha(0.34),
                danger_text: Color::srgb(0xF87171),
            }
        } else {
            Self {
                bg: Color::srgb(0xFAF9F7),
                surface: Color::srgb(0xFFFFFF),
                surface_subtle: Color::srgb(0xF4F3EF),
                tab_active: Color::srgb(0xEAE8E3),
                tab_hover: Color::srgb(0xF1EFEA),
                tab_press: Color::srgb(0xE3E0D9),
                border: Color::srgb(0xDFDDD6),
                hairline: Color::BLACK.alpha(0.07),
                text: Color::srgb(0x1F2024),
                text_secondary: Color::srgb(0x656870),
                text_muted: Color::srgb(0x888B94),
                placeholder: Color::srgb(0x9FA2AA),
                accent: Color::srgb(0x2563EB),
                caret: Color::srgb(0x2563EB),
                selection: Color::srgb(0x2563EB).alpha(0.18),
                dirty_dot: Color::srgb(0x2563EB),
                find_match: Color::srgb(0xFACC15).alpha(0.38),
                find_active: Color::srgb(0xF59E0B).alpha(0.55),
                find_active_ring: Color::srgb(0xD97706),
                button_hover: Color::BLACK.alpha(0.055),
                button_press: Color::BLACK.alpha(0.10),
                tab_close_hover: Color::BLACK.alpha(0.03),
                tab_close_press: Color::BLACK.alpha(0.06),
                segment_track: Color::srgb(0xEFEDE8),
                segment_active: Color::srgb(0xFFFFFF),
                input_bg: Color::srgb(0xF6F5F1),
                input_border: Color::srgb(0xDBD8D0),
                shadow_sm: Color::BLACK.alpha(0.08),
                shadow_lg: Color::BLACK.alpha(0.14),
                scrollbar_rest: Color::BLACK.alpha(0.18),
                scrollbar_hover: Color::BLACK.alpha(0.34),
                danger_text: Color::srgb(0xDC2626),
            }
        }
    }
}

// Official OpenCode-Rune icon set (adapted from `themes/opencode/src/icons.rs` in anomalyco/rune).
pub static ICON_PLUS: Icon = Icon {
    name: "plus",
    view: 16.0,
    body: r#"<path d="M8 2.5V8M8 8V13.5M8 8H2.5M8 8H13.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/>"#,
};

pub static ICON_MINUS: Icon = Icon {
    name: "minus",
    view: 16.0,
    body: r#"<path d="M2.5 8H13.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/>"#,
};

pub static ICON_CLOSE: Icon = Icon {
    name: "close",
    view: 16.0,
    body: r#"<path d="M4.5 11.5L8 8M8 8L11.5 4.5M8 8L4.5 4.5M8 8L11.5 11.5" stroke-linecap="round" stroke="currentColor"/>"#,
};

pub static ICON_SEARCH: Icon = Icon {
    name: "magnifying-glass",
    view: 16.0,
    body: r#"<path d="M11.5 7C11.5 9.48528 9.48528 11.5 7 11.5C4.51472 11.5 2.5 9.48528 2.5 7C2.5 4.51472 4.51472 2.5 7 2.5C9.48528 2.5 11.5 4.51472 11.5 7Z" stroke="currentColor"/><path d="M13.5 13.5L10.5 10.5" stroke-linecap="round" stroke="currentColor"/>"#,
};

pub static ICON_CHEVRON_UP: Icon = Icon {
    name: "chevron-up",
    view: 16.0,
    body: r#"<path d="M4.5 9.5L8 6.5L11.5 9.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/>"#,
};

pub static ICON_CHEVRON_DOWN: Icon = Icon {
    name: "chevron-down",
    view: 16.0,
    body: r#"<g transform="rotate(180 8 8)"><path d="M4.5 9.5L8 6.5L11.5 9.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/></g>"#,
};

pub static ICON_SETTINGS: Icon = Icon {
    name: "settings-gear",
    view: 16.0,
    body: r#"<path d="M1.5 11V5L8 1L14.5 5V11L8 15L1.5 11Z" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/><path d="M10.5 8C10.5 9.38071 9.38071 10.5 8 10.5C6.61929 10.5 5.5 9.38071 5.5 8C5.5 6.61929 6.61929 5.5 8 5.5C9.38071 5.5 10.5 6.61929 10.5 8Z" stroke="currentColor"/>"#,
};

pub static ICON_COPY: Icon = Icon {
    name: "copy",
    view: 16.0,
    body: r#"<path d="M9.5 3.5V1.5H1.5V10.5H4.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/><path d="M6.5 14.5V5.5H14.5V14.5H6.5Z" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/>"#,
};

pub static ICON_CHECK: Icon = Icon {
    name: "check",
    view: 16.0,
    body: r#"<path d="M4.5 7.5L7 11.5L11.5 4.5" stroke-linecap="round" stroke-linejoin="round" stroke="currentColor"/>"#,
};
