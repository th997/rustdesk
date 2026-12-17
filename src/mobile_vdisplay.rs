use serde_derive::{Deserialize, Serialize};

pub const PLUGIN_ID: &str = "rdesk.mobile_vdisplay";
pub const FFI_OPTION_CMD_KEY: &str = "__mobile_vdisplay_cmd__";
pub const MIN_DIM: u32 = 480;
pub const MAX_DIM: u32 = 3840;
#[cfg(any(target_os = "linux", target_os = "macos", test))]
const MAX_CMD_BYTES: usize = 8192;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DisplayRect {
    pub x: i32,
    pub y: i32,
    pub w: u32,
    pub h: u32,
}

impl DisplayRect {
    #[cfg(any(target_os = "linux", target_os = "macos", test))]
    pub fn contains_center(&self, other: DisplayRect) -> bool {
        let cx = other.x.saturating_add((other.w as i32) / 2);
        let cy = other.y.saturating_add((other.h as i32) / 2);
        let right = self.x.saturating_add(self.w as i32);
        let bottom = self.y.saturating_add(self.h as i32);
        cx >= self.x && cx < right && cy >= self.y && cy < bottom
    }
}

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(tag = "cmd", rename_all = "snake_case")]
pub enum MobileVDisplayCmd {
    Enable { width: u32, height: u32 },
    Resize { width: u32, height: u32 },
    Disable,
    ListWindows,
    FocusWindow { window_id: String },
    ReturnWindow { window_id: String },
}

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct RemoteWindowInfo {
    pub id: String,
    pub app: String,
    pub title: String,
    pub on_vdisplay: bool,
    pub focused: bool,
}

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum MobileVDisplayEvent {
    VdisplayState {
        active: bool,
        display_index: i32,
        width: u32,
        height: u32,
        output: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        error: Option<String>,
    },
    WindowList {
        windows: Vec<RemoteWindowInfo>,
        #[serde(skip_serializing_if = "Option::is_none")]
        focused_window_id: Option<String>,
    },
    Error {
        message: String,
    },
}

pub fn sanitize_resolution(width: u32, height: u32) -> Result<(u32, u32), String> {
    if width == 0 || height == 0 || width > 16384 || height > 16384 {
        return Err(format!(
            "Invalid resolution {}x{}: expected 1..=16384",
            width, height
        ));
    }
    let norm = |v: u32| -> u32 {
        let clamped = v.clamp(MIN_DIM, MAX_DIM);
        ((clamped / 8) * 8).max(MIN_DIM)
    };
    Ok((norm(width), norm(height)))
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
pub fn clamp_rect_to_bounds(saved: DisplayRect, bounds: DisplayRect) -> DisplayRect {
    let max_w = bounds.w.max(200);
    let max_h = bounds.h.max(200);
    let w = saved.w.clamp(200, max_w);
    let h = saved.h.clamp(150, max_h);
    let max_x = bounds.x.saturating_add(max_w.saturating_sub(w) as i32);
    let max_y = bounds.y.saturating_add(max_h.saturating_sub(h) as i32);
    let x = saved.x.clamp(bounds.x, max_x.max(bounds.x));
    let y = saved.y.clamp(bounds.y, max_y.max(bounds.y));
    DisplayRect { x, y, w, h }
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
pub fn fallback_primary_rect(orig: DisplayRect, bounds: DisplayRect) -> DisplayRect {
    let w = orig.w.clamp(320, (bounds.w * 4 / 5).max(320));
    let h = orig.h.clamp(240, (bounds.h * 4 / 5).max(240));
    let x = bounds.x.saturating_add(((bounds.w.saturating_sub(w)) / 2) as i32);
    let y = bounds.y.saturating_add(((bounds.h.saturating_sub(h)) / 2) as i32);
    DisplayRect { x, y, w, h }
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub fn is_supported() -> bool {
    #[cfg(target_os = "linux")]
    {
        crate::platform::linux_virtual_display::is_supported()
    }
    #[cfg(target_os = "macos")]
    {
        crate::platform::macos_virtual_display::is_supported()
    }
}

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
#[allow(dead_code)]
pub fn is_supported() -> bool {
    false
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub fn cleanup_all() {
    #[cfg(target_os = "linux")]
    crate::platform::linux_virtual_display::cleanup_all();
    #[cfg(target_os = "macos")]
    crate::platform::macos_virtual_display::cleanup_all();
}

#[cfg(not(any(target_os = "linux", target_os = "macos")))]
#[allow(dead_code)]
pub fn cleanup_all() {}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
pub fn parse_command_json(raw: &[u8]) -> Result<MobileVDisplayCmd, String> {
    if raw.len() > MAX_CMD_BYTES {
        return Err(format!("Command payload too large ({} bytes)", raw.len()));
    }
    serde_json::from_slice::<MobileVDisplayCmd>(raw)
        .map_err(|e| format!("Invalid mobile_vdisplay command: {e}"))
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
pub fn handle_command_json(raw: &[u8]) -> Vec<String> {
    let cmd = match parse_command_json(raw) {
        Ok(c) => c,
        Err(message) => {
            hbb_common::log::warn!("mobile_vdisplay parse error: {message}");
            return serialize_events(vec![MobileVDisplayEvent::Error { message }]);
        }
    };
    #[cfg(target_os = "linux")]
    let events = crate::platform::linux_virtual_display::handle_cmd(cmd);
    #[cfg(target_os = "macos")]
    let events = crate::platform::macos_virtual_display::handle_cmd(cmd);
    for evt in &events {
        if let MobileVDisplayEvent::Error { message } = evt {
            hbb_common::log::warn!("mobile_vdisplay error: {message}");
        }
    }
    serialize_events(events)
}

#[cfg(any(target_os = "linux", target_os = "macos", test))]
fn serialize_events(events: Vec<MobileVDisplayEvent>) -> Vec<String> {
    events
        .into_iter()
        .filter_map(|evt| match serde_json::to_string(&evt) {
            Ok(s) => Some(s),
            Err(e) => {
                hbb_common::log::error!("Failed to serialize mobile_vdisplay event: {e}");
                None
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitize_resolution_clamps_and_aligns_to_8() {
        assert_eq!(sanitize_resolution(393, 750), Ok((480, 744)));
        assert_eq!(sanitize_resolution(725, 1379), Ok((720, 1376)));
        assert_eq!(sanitize_resolution(5000, 1080), Ok((3840, 1080)));
        assert!(sanitize_resolution(0, 720).is_err());
        assert!(sanitize_resolution(720, 20000).is_err());
    }

    #[test]
    fn command_and_event_json_roundtrip() {
        let cmd = parse_command_json(br#"{"cmd":"enable","width":720,"height":1376}"#).unwrap();
        assert_eq!(
            cmd,
            MobileVDisplayCmd::Enable {
                width: 720,
                height: 1376
            }
        );

        let focus =
            parse_command_json(br#"{"cmd":"focus_window","window_id":"0x02a00003"}"#).unwrap();
        assert_eq!(
            focus,
            MobileVDisplayCmd::FocusWindow {
                window_id: "0x02a00003".to_string()
            }
        );

        let oversized = vec![b' '; MAX_CMD_BYTES + 1];
        assert!(parse_command_json(&oversized).is_err());

        let evts = serialize_events(vec![MobileVDisplayEvent::VdisplayState {
            active: true,
            display_index: 1,
            width: 720,
            height: 1376,
            output: "HDMI-0".to_string(),
            error: None,
        }]);
        assert_eq!(evts.len(), 1);
        assert!(evts[0].contains(r#""event":"vdisplay_state""#));
        assert!(evts[0].contains(r#""display_index":1"#));
    }

    #[test]
    fn clamp_rect_keeps_window_inside_primary_display() {
        let primary = DisplayRect {
            x: 0,
            y: 25,
            w: 1920,
            h: 1055,
        };
        let offscreen = DisplayRect {
            x: 1920,
            y: 0,
            w: 1200,
            h: 900,
        };
        let clamped = clamp_rect_to_bounds(offscreen, primary);
        assert_eq!(clamped.x, 720);
        assert_eq!(clamped.y, 25);
        assert_eq!(clamped.w, 1200);
        assert_eq!(clamped.h, 900);
    }
}
