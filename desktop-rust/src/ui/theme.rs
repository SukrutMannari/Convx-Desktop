use crate::models::{AccentStyle, FontStyle, ThemeMode};
use crate::store::ArtworkPalette;
use egui::{Color32, Context, CornerRadius, FontData, FontDefinitions, FontFamily, Pos2, Rect, Sense, Stroke, StrokeKind, Ui, Vec2, Visuals};
use std::sync::Arc;

// MARK: - Embedded Convx Fonts (Bundled Inside Single Binary Across All 6 Platforms!)

const FONT_GOOGLE_SANS: &[u8] = include_bytes!("../../assets/fonts/google_sans_flex.ttf");
const FONT_CHILLAX_BOLD: &[u8] = include_bytes!("../../assets/fonts/chillax_bold.otf");
const FONT_OUTFIT: &[u8] = include_bytes!("../../assets/fonts/outfit.ttf");
const FONT_PLUS_JAKARTA: &[u8] = include_bytes!("../../assets/fonts/plus_jakarta_sans.ttf");

pub fn install_fonts(ctx: &Context, choice: FontStyle) {
    let mut fonts = FontDefinitions::default();
    fonts.font_data.insert("google_sans".into(), Arc::new(FontData::from_static(FONT_GOOGLE_SANS)));
    fonts.font_data.insert("chillax_bold".into(), Arc::new(FontData::from_static(FONT_CHILLAX_BOLD)));
    fonts.font_data.insert("outfit".into(), Arc::new(FontData::from_static(FONT_OUTFIT)));
    fonts.font_data.insert("plus_jakarta".into(), Arc::new(FontData::from_static(FONT_PLUS_JAKARTA)));

    let primary = match choice {
        FontStyle::SystemClean | FontStyle::GoogleSans => "google_sans",
        FontStyle::Chillax => "chillax_bold",
        FontStyle::Outfit => "outfit",
        FontStyle::PlusJakarta => "plus_jakarta",
    };

    if let Some(prop) = fonts.families.get_mut(&FontFamily::Proportional) {
        prop.insert(0, primary.into());
        if primary != "google_sans" {
            prop.insert(1, "google_sans".into());
        }
    }
    fonts.families.insert(
        FontFamily::Name("wordmark".into()),
        vec!["chillax_bold".into(), "google_sans".into()],
    );
    ctx.set_fonts(fonts);
}

// MARK: - Apple Music macOS 26 Liquid Glass Palette & Visuals

#[derive(Clone, Copy)]
pub struct ConvxPalette {
    pub is_dark: bool,
    pub window_bg: Color32,
    pub sidebar_bg: Color32,
    pub surface: Color32,
    pub surface_hover: Color32,
    pub glass_fill: Color32,
    pub glass_stroke: Color32,
    pub text_primary: Color32,
    pub text_secondary: Color32,
    pub text_muted: Color32,
    pub accent: Color32,
    pub spotify_green: Color32,
}

impl ConvxPalette {
    pub fn build(mode: ThemeMode, accent_style: AccentStyle, art_palette: ArtworkPalette, glass_alpha: f32) -> Self {
        let accent = match accent_style {
            AccentStyle::DynamicArtwork => art_palette.accent,
            other => {
                let [r, g, b] = other.rgb();
                Color32::from_rgb(r, g, b)
            }
        };
        let ga = (glass_alpha.clamp(0.45, 0.96) * 255.0) as u8;
        let spotify_green = Color32::from_rgb(29, 185, 84);

        match mode {
            ThemeMode::Light => Self {
                is_dark: false,
                window_bg: Color32::from_rgb(246, 246, 248),
                sidebar_bg: Color32::from_rgba_unmultiplied(236, 236, 240, ga),
                surface: Color32::from_rgb(255, 255, 255),
                surface_hover: Color32::from_rgba_unmultiplied(0, 0, 0, 14),
                glass_fill: Color32::from_rgba_unmultiplied(252, 252, 255, ga.max(215)),
                glass_stroke: Color32::from_rgba_unmultiplied(0, 0, 0, 26),
                text_primary: Color32::from_rgb(18, 18, 22),
                text_secondary: Color32::from_rgb(98, 98, 108),
                text_muted: Color32::from_rgb(142, 142, 152),
                accent,
                spotify_green,
            },
            ThemeMode::PureBlack => Self {
                is_dark: true,
                window_bg: Color32::from_rgb(0, 0, 0),
                sidebar_bg: Color32::from_rgba_unmultiplied(12, 12, 15, ga),
                surface: Color32::from_rgb(18, 18, 22),
                surface_hover: Color32::from_rgba_unmultiplied(255, 255, 255, 16),
                glass_fill: Color32::from_rgba_unmultiplied(20, 20, 26, ga.max(215)),
                glass_stroke: Color32::from_rgba_unmultiplied(255, 255, 255, 34),
                text_primary: Color32::from_rgb(248, 248, 252),
                text_secondary: Color32::from_rgb(164, 164, 174),
                text_muted: Color32::from_rgb(112, 112, 122),
                accent,
                spotify_green,
            },
            ThemeMode::Dark => Self {
                is_dark: true,
                window_bg: Color32::from_rgb(22, 22, 26),
                sidebar_bg: Color32::from_rgba_unmultiplied(28, 28, 34, ga),
                surface: Color32::from_rgb(34, 34, 40),
                surface_hover: Color32::from_rgba_unmultiplied(255, 255, 255, 16),
                glass_fill: Color32::from_rgba_unmultiplied(36, 36, 44, ga.max(220)),
                glass_stroke: Color32::from_rgba_unmultiplied(255, 255, 255, 36),
                text_primary: Color32::from_rgb(246, 246, 250),
                text_secondary: Color32::from_rgb(168, 168, 178),
                text_muted: Color32::from_rgb(118, 118, 128),
                accent,
                spotify_green,
            },
        }
    }

    pub fn apply(&self, ctx: &Context) {
        let mut visuals = if self.is_dark { Visuals::dark() } else { Visuals::light() };
        visuals.panel_fill = self.window_bg;
        visuals.window_fill = self.glass_fill;
        visuals.window_stroke = Stroke::new(1.0_f32, self.glass_stroke);
        visuals.window_corner_radius = CornerRadius::same(16);
        visuals.selection.bg_fill = self.accent.gamma_multiply(0.28);
        visuals.selection.stroke = Stroke::new(1.0_f32, self.accent);
        visuals.widgets.noninteractive.fg_stroke.color = self.text_primary;
        visuals.widgets.inactive.bg_fill = self.surface;
        visuals.widgets.inactive.weak_bg_fill = self.surface;
        visuals.widgets.inactive.corner_radius = CornerRadius::same(9);
        visuals.widgets.hovered.bg_fill = self.surface_hover;
        visuals.widgets.hovered.corner_radius = CornerRadius::same(9);
        visuals.widgets.active.bg_fill = self.accent.gamma_multiply(0.3);
        visuals.widgets.active.corner_radius = CornerRadius::same(9);
        visuals.override_text_color = Some(self.text_primary);
        ctx.set_visuals(visuals);
    }
}

// MARK: - Custom GPU Widgets (Apple Music Scrubber, Convx Waveform Seek Bar, Mesh Gradient)

pub fn paint_mesh_gradient(painter: &egui::Painter, rect: Rect, pal: ArtworkPalette, time: f64) {
    painter.rect_filled(rect, 0.0, Color32::from_rgb(12, 12, 18));

    let t = time * 0.28;
    let anchors = [
        (0.22f32, 0.24f32, 1.0f64, pal.c0),
        (0.78, 0.22, 0.85, pal.c1),
        (0.74, 0.78, 1.15, pal.c2),
        (0.24, 0.76, 0.92, pal.c3),
    ];
    let base_r = rect.width().max(rect.height()) * 0.48;

    // Multi-ring soft radial bloom (super fast on GPU, 60–120 FPS!)
    for (i, (ax, ay, spd, color)) in anchors.iter().enumerate() {
        let cx = rect.left() + (*ax + 0.12 * (t * spd + i as f64 * 1.7).cos() as f32) * rect.width();
        let cy = rect.top() + (*ay + 0.12 * (t * spd * 0.9 + i as f64 * 2.3).sin() as f32) * rect.height();
        let center = Pos2::new(cx, cy);
        for ring in (1..=8).rev() {
            let frac = ring as f32 / 8.0;
            let alpha = ((1.0 - frac * 0.85).powi(2) * 52.0) as u8;
            let c = Color32::from_rgba_unmultiplied(color.r(), color.g(), color.b(), alpha);
            painter.circle_filled(center, base_r * frac, c);
        }
    }

    // Subtle readability scrim
    painter.rect_filled(rect, 0.0, Color32::from_rgba_unmultiplied(0, 0, 0, 88));
}

/// Interactive Apple Music thin capsule scrubber; returns Some(new_fraction) if user clicked/dragged
pub fn apple_scrubber(
    ui: &mut Ui,
    progress: f32,
    width: f32,
    height: f32,
    fill: Color32,
    track: Color32,
) -> Option<f32> {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(width, height.max(14.0)), Sense::click_and_drag());
    let hovered = resp.hovered() || resp.dragged();
    let bar_h = if hovered { height + 2.0 } else { height };
    let bar_rect = Rect::from_center_size(rect.center(), Vec2::new(rect.width(), bar_h));
    let p = ui.painter();
    p.rect_filled(bar_rect, bar_h * 0.5, track);

    let frac = if resp.dragged() || resp.clicked() {
        resp.interact_pointer_pos()
            .map(|pos| ((pos.x - bar_rect.left()) / bar_rect.width().max(1.0)).clamp(0.0, 1.0))
            .unwrap_or(progress)
    } else {
        progress.clamp(0.0, 1.0)
    };

    let fill_w = (bar_rect.width() * frac).max(bar_h);
    let fill_rect = Rect::from_min_size(bar_rect.min, Vec2::new(fill_w, bar_h));
    p.rect_filled(fill_rect, bar_h * 0.5, fill);

    if resp.drag_stopped() || resp.clicked() {
        Some(frac)
    } else {
        None
    }
}

/// Convx Signature Interactive Waveform Seek Bar
pub fn waveform_scrubber(
    ui: &mut Ui,
    bars: &[f32],
    progress: f32,
    width: f32,
    height: f32,
    fill: Color32,
    track: Color32,
) -> Option<f32> {
    let (rect, resp) = ui.allocate_exact_size(Vec2::new(width, height.max(18.0)), Sense::click_and_drag());
    let frac = if resp.dragged() || resp.clicked() {
        resp.interact_pointer_pos()
            .map(|pos| ((pos.x - rect.left()) / rect.width().max(1.0)).clamp(0.0, 1.0))
            .unwrap_or(progress)
    } else {
        progress.clamp(0.0, 1.0)
    };

    let p = ui.painter();
    let count = bars.len().max(1);
    let gap = 2.0;
    let bar_w = ((rect.width() - gap * (count as f32 - 1.0)) / count as f32).max(1.5);

    for (i, amp) in bars.iter().enumerate() {
        let bar_frac = i as f32 / (count.saturating_sub(1).max(1)) as f32;
        let x = rect.left() + i as f32 * (bar_w + gap);
        let bh = (rect.height() * (*amp)).max(3.0);
        let r = Rect::from_center_size(Pos2::new(x + bar_w * 0.5, rect.center().y), Vec2::new(bar_w, bh));
        p.rect_filled(r, CornerRadius::same(2), if bar_frac <= frac { fill } else { track });
    }

    if resp.drag_stopped() || resp.clicked() {
        Some(frac)
    } else {
        None
    }
}

pub fn paint_glass_pill(painter: &egui::Painter, rect: Rect, rounding: f32, pal: &ConvxPalette) {
    // Layered ambient Liquid Glass depth shadow
    let outer_shadow = rect.translate(Vec2::new(0.0, 8.0)).expand(4.0);
    painter.rect_filled(outer_shadow, rounding + 4.0, Color32::from_rgba_unmultiplied(0, 0, 0, if pal.is_dark { 64 } else { 22 }));
    let tight_shadow = rect.translate(Vec2::new(0.0, 3.0)).expand(1.5);
    painter.rect_filled(tight_shadow, rounding + 1.5, Color32::from_rgba_unmultiplied(0, 0, 0, if pal.is_dark { 82 } else { 28 }));
    // Frosted translucent glass body
    painter.rect_filled(rect, rounding, pal.glass_fill);
    // Top specular sheen (macOS 26 Liquid Glass rim highlight)
    let sheen = Rect::from_min_max(
        Pos2::new(rect.left() + rounding * 0.45, rect.top() + 1.0),
        Pos2::new(rect.right() - rounding * 0.45, rect.top() + 2.5),
    );
    painter.rect_filled(sheen, 1.0, Color32::from_rgba_unmultiplied(255, 255, 255, if pal.is_dark { 46 } else { 150 }));
    // Crisp glass edge stroke
    painter.rect_stroke(rect, rounding, Stroke::new(1.0_f32, pal.glass_stroke), StrokeKind::Inside);
}
