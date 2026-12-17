use crate::mobile_vdisplay::{
    clamp_rect_to_bounds, fallback_primary_rect, sanitize_resolution, DisplayRect,
    MobileVDisplayCmd, MobileVDisplayEvent, RemoteWindowInfo,
};
use hbb_common::log;
use serde_derive::Deserialize;
use std::{
    collections::HashMap,
    ffi::CStr,
    os::raw::c_char,
    sync::Mutex,
    thread,
    time::Duration,
};

extern "C" {
    fn MacVirtualDisplaySupported() -> bool;
    fn MacIsAccessibilityTrusted() -> bool;
    fn MacVirtualDisplayEnable(width: u32, height: u32, out_display_id: *mut u32) -> bool;
    fn MacVirtualDisplayDisable();
    fn MacVirtualDisplayForceMode(display_id: u32, width: u32, height: u32) -> bool;
    fn MacGetDisplayVisibleBounds(
        display_id: u32,
        out_x: *mut i32,
        out_y: *mut i32,
        out_w: *mut i32,
        out_h: *mut i32,
    ) -> bool;
    fn MacListAppWindowsJson() -> *mut c_char;
    fn MacMoveResizeWindow(
        window_id: u32,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        activate: bool,
    ) -> bool;
    fn MacFreeCString(ptr: *mut c_char);
}

#[derive(Debug, Clone, Deserialize)]
struct RawMacWindow {
    id: u32,
    app: String,
    title: String,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
}

#[derive(Default)]
struct MacVDisplayState {
    active: bool,
    display_id: u32,
    display_index: i32,
    mode_size: Option<(u32, u32)>,
    vdisplay_rect: Option<DisplayRect>,
    primary_rect: Option<DisplayRect>,
    focused_window_id: Option<u32>,
    saved_rects: HashMap<u32, DisplayRect>,
}

lazy_static::lazy_static! {
    static ref STATE: Mutex<MacVDisplayState> = Mutex::new(MacVDisplayState::default());
}

fn should_skip_reconfigure(
    active: bool,
    current_size: Option<(u32, u32)>,
    target_w: u32,
    target_h: u32,
) -> bool {
    active && current_size == Some((target_w, target_h))
}

pub fn is_supported() -> bool {
    unsafe { MacVirtualDisplaySupported() }
}

fn find_primary_and_virtual_in_service(
    display_id: u32,
    w: u32,
    h: u32,
) -> Option<(usize, DisplayRect, Option<(u32, DisplayRect)>)> {
    let id_str = display_id.to_string();
    let displays = crate::display_service::try_get_displays().ok()?;
    let primary_info = displays
        .iter()
        .find(|d| d.is_primary())
        .or_else(|| displays.first())
        .map(|d| {
            let pid = d.name().parse::<u32>().unwrap_or(0);
            let (px, py) = d.origin();
            (
                pid,
                DisplayRect {
                    x: px,
                    y: py,
                    w: d.width() as u32,
                    h: d.height() as u32,
                },
            )
        });

    for (idx, d) in displays.iter().enumerate() {
        if d.name() == id_str && d.width() == w as usize && d.height() == h as usize {
            let (ox, oy) = d.origin();
            return Some((
                idx,
                DisplayRect {
                    x: ox,
                    y: oy,
                    w,
                    h,
                },
                primary_info,
            ));
        }
    }
    None
}

fn get_visible_bounds(display_id: u32, fallback: DisplayRect) -> DisplayRect {
    let mut x = 0i32;
    let mut y = 0i32;
    let mut w = 0i32;
    let mut h = 0i32;
    let ok = unsafe { MacGetDisplayVisibleBounds(display_id, &mut x, &mut y, &mut w, &mut h) };
    if ok && w > 0 && h > 0 {
        DisplayRect {
            x,
            y,
            w: w as u32,
            h: h as u32,
        }
    } else {
        fallback
    }
}

fn parse_raw_mac_windows(
    json_str: &str,
    vdisplay: Option<DisplayRect>,
) -> Result<Vec<(RemoteWindowInfo, DisplayRect)>, String> {
    let raw: Vec<RawMacWindow> =
        serde_json::from_str(json_str).map_err(|e| format!("Invalid macOS window JSON: {e}"))?;
    Ok(raw
        .into_iter()
        .map(|w| {
            let rect = DisplayRect {
                x: w.x,
                y: w.y,
                w: w.w,
                h: w.h,
            };
            let on_vdisplay = vdisplay.map_or(false, |vd| vd.contains_center(rect));
            (
                RemoteWindowInfo {
                    id: w.id.to_string(),
                    app: w.app,
                    title: w.title,
                    on_vdisplay,
                    focused: false,
                },
                rect,
            )
        })
        .collect())
}

fn query_mac_windows(vdisplay: Option<DisplayRect>) -> Result<Vec<(RemoteWindowInfo, DisplayRect)>, String> {
    let ptr = unsafe { MacListAppWindowsJson() };
    if ptr.is_null() {
        return Err("Failed to query macOS windows".to_string());
    }
    let json_str = unsafe {
        let s = CStr::from_ptr(ptr).to_string_lossy().into_owned();
        MacFreeCString(ptr);
        s
    };
    parse_raw_mac_windows(&json_str, vdisplay)
}

fn move_windows_back_to_primary(state: &mut MacVDisplayState) {
    let Some(primary_rect) = state.primary_rect else {
        state.saved_rects.clear();
        state.focused_window_id = None;
        return;
    };
    let current = query_mac_windows(state.vdisplay_rect).unwrap_or_default();
    let mut to_restore: HashMap<u32, DisplayRect> = HashMap::new();
    for (info, cur_rect) in &current {
        if let Ok(wid) = info.id.parse::<u32>() {
            if info.on_vdisplay || state.saved_rects.contains_key(&wid) {
                let target = state
                    .saved_rects
                    .get(&wid)
                    .copied()
                    .map(|saved| clamp_rect_to_bounds(saved, primary_rect))
                    .unwrap_or_else(|| fallback_primary_rect(*cur_rect, primary_rect));
                to_restore.insert(wid, target);
            }
        }
    }
    for (wid, saved) in state.saved_rects.drain() {
        to_restore
            .entry(wid)
            .or_insert_with(|| clamp_rect_to_bounds(saved, primary_rect));
    }
    for (wid, target) in to_restore {
        unsafe {
            let _ = MacMoveResizeWindow(
                wid,
                target.x,
                target.y,
                target.w as i32,
                target.h as i32,
                false,
            );
        }
    }
    state.focused_window_id = None;
}

fn enable_or_resize_locked(
    state: &mut MacVDisplayState,
    raw_w: u32,
    raw_h: u32,
) -> Vec<MobileVDisplayEvent> {
    let (w, h) = match sanitize_resolution(raw_w, raw_h) {
        Ok(res) => res,
        Err(message) => return vec![MobileVDisplayEvent::Error { message }],
    };

    if should_skip_reconfigure(state.active, state.mode_size, w, h) && state.display_id != 0 {
        if let Some((idx, vd_bounds, primary_info)) =
            find_primary_and_virtual_in_service(state.display_id, w, h)
        {
            let visible_vd = get_visible_bounds(state.display_id, vd_bounds);
            state.display_index = idx as i32;
            state.vdisplay_rect = Some(visible_vd);
            if let Some((pid, pbounds)) = primary_info {
                state.primary_rect = Some(if pid > 0 {
                    get_visible_bounds(pid, pbounds)
                } else {
                    pbounds
                });
            }
            return vec![
                MobileVDisplayEvent::VdisplayState {
                    active: true,
                    display_index: idx as i32,
                    width: w,
                    height: h,
                    output: format!("Virtual-{}", state.display_id),
                    error: None,
                },
                list_windows_locked(state),
            ];
        }
    }

    let was_active = state.active;
    let initial_candidate = if !was_active && unsafe { MacIsAccessibilityTrusted() } {
        query_mac_windows(None)
            .ok()
            .and_then(|list| {
                list.into_iter().next().and_then(|(info, rect)| {
                    info.id.parse::<u32>().ok().map(|wid| (wid, rect))
                })
            })
    } else {
        None
    };

    let mut display_id = 0u32;
    let ok = unsafe { MacVirtualDisplayEnable(w, h, &mut display_id) };
    if !ok || display_id == 0 {
        return vec![MobileVDisplayEvent::Error {
            message: "Failed to create or resize macOS virtual display".to_string(),
        }];
    }

    let mut found = None;
    for attempt in 0..60 {
        if let Some(info) = find_primary_and_virtual_in_service(display_id, w, h) {
            found = Some(info);
            break;
        }
        if attempt == 25 {
            log::info!(
                "macOS virtual display {display_id} still waiting for {w}x{h} at 2.5s, forcing mode"
            );
            unsafe {
                let _ = MacVirtualDisplayForceMode(display_id, w, h);
            }
        }
        thread::sleep(Duration::from_millis(100));
    }

    let Some((idx, vd_bounds, primary_info)) = found else {
        let avail = crate::display_service::try_get_displays()
            .map(|ds| {
                ds.into_iter()
                    .map(|d| format!("{}({}x{})", d.name(), d.width(), d.height()))
                    .collect::<Vec<_>>()
                    .join(",")
            })
            .unwrap_or_else(|e| format!("err:{e}"));
        log::warn!(
            "macOS virtual display {display_id} did not come online at {w}x{h} after 6s; displays=[{avail}]"
        );
        if !state.active {
            unsafe { MacVirtualDisplayDisable() };
        }
        return vec![MobileVDisplayEvent::Error {
            message: format!("macOS virtual display {display_id} did not come online at {w}x{h}"),
        }];
    };

    let visible_vd = get_visible_bounds(display_id, vd_bounds);
    state.active = true;
    state.display_id = display_id;
    state.display_index = idx as i32;
    state.mode_size = Some((w, h));
    state.vdisplay_rect = Some(visible_vd);
    if let Some((pid, pbounds)) = primary_info {
        state.primary_rect = Some(if pid > 0 {
            get_visible_bounds(pid, pbounds)
        } else {
            pbounds
        });
    }
    log::info!(
        "macOS virtual display {display_id} ready at {w}x{h} visible=({},{},{}x{})",
        visible_vd.x,
        visible_vd.y,
        visible_vd.w,
        visible_vd.h
    );

    if let Err(e) = crate::display_service::check_displays_changed() {
        log::debug!("check_displays_changed after macOS vdisplay enable: {e}");
    }

    if !was_active {
        if let Some((wid, orig_rect)) = initial_candidate {
            state.saved_rects.entry(wid).or_insert(orig_rect);
            let moved = unsafe {
                MacMoveResizeWindow(
                    wid,
                    visible_vd.x,
                    visible_vd.y,
                    visible_vd.w as i32,
                    visible_vd.h as i32,
                    true,
                )
            };
            if moved {
                state.focused_window_id = Some(wid);
            }
        } else if !unsafe { MacIsAccessibilityTrusted() } {
            log::warn!("macOS Accessibility not trusted; skipping initial window move");
        }
    } else if let Some(focused_id) = state.focused_window_id {
        unsafe {
            let _ = MacMoveResizeWindow(
                focused_id,
                visible_vd.x,
                visible_vd.y,
                visible_vd.w as i32,
                visible_vd.h as i32,
                true,
            );
        }
    }

    vec![
        MobileVDisplayEvent::VdisplayState {
            active: true,
            display_index: idx as i32,
            width: w,
            height: h,
            output: format!("Virtual-{display_id}"),
            error: None,
        },
        list_windows_locked(state),
    ]
}

fn list_windows_locked(state: &MacVDisplayState) -> MobileVDisplayEvent {
    let windows = match query_mac_windows(state.vdisplay_rect) {
        Ok(list) => list
            .into_iter()
            .map(|(mut info, _)| {
                if state.focused_window_id.map(|id| id.to_string()).as_deref() == Some(&info.id) {
                    info.focused = true;
                }
                info
            })
            .collect(),
        Err(message) => return MobileVDisplayEvent::Error { message },
    };
    MobileVDisplayEvent::WindowList {
        windows,
        focused_window_id: state.focused_window_id.map(|id| id.to_string()),
    }
}

fn disable_locked(state: &mut MacVDisplayState) -> MobileVDisplayEvent {
    if !state.active && state.display_id == 0 {
        return MobileVDisplayEvent::VdisplayState {
            active: false,
            display_index: -1,
            width: 0,
            height: 0,
            output: String::new(),
            error: None,
        };
    }

    move_windows_back_to_primary(state);
    unsafe { MacVirtualDisplayDisable() };

    state.active = false;
    state.display_id = 0;
    state.display_index = -1;
    state.mode_size = None;
    state.vdisplay_rect = None;
    state.saved_rects.clear();
    state.focused_window_id = None;

    if let Err(e) = crate::display_service::check_displays_changed() {
        log::debug!("check_displays_changed after macOS vdisplay disable: {e}");
    }

    MobileVDisplayEvent::VdisplayState {
        active: false,
        display_index: -1,
        width: 0,
        height: 0,
        output: String::new(),
        error: None,
    }
}

pub fn handle_cmd(cmd: MobileVDisplayCmd) -> Vec<MobileVDisplayEvent> {
    let mut state = match STATE.lock() {
        Ok(s) => s,
        Err(e) => e.into_inner(),
    };

    match cmd {
        MobileVDisplayCmd::Enable { width, height }
        | MobileVDisplayCmd::Resize { width, height } => {
            enable_or_resize_locked(&mut state, width, height)
        }
        MobileVDisplayCmd::Disable => vec![disable_locked(&mut state)],
        MobileVDisplayCmd::ListWindows => vec![list_windows_locked(&state)],
        MobileVDisplayCmd::FocusWindow { window_id } => {
            let Some(vd_rect) = state.vdisplay_rect else {
                return vec![MobileVDisplayEvent::Error {
                    message: "Virtual display is not active".to_string(),
                }];
            };
            if !unsafe { MacIsAccessibilityTrusted() } {
                return vec![MobileVDisplayEvent::Error {
                    message: "需要在 macOS“系统设置 -> 隐私与安全性 -> 辅助功能”中允许 RDesk 控制窗口".to_string(),
                }];
            }
            let Ok(wid) = window_id.trim().parse::<u32>() else {
                return vec![MobileVDisplayEvent::Error {
                    message: "Invalid macOS window ID".to_string(),
                }];
            };
            if let Ok(current) = query_mac_windows(Some(vd_rect)) {
                if let Some((info, cur_rect)) = current.into_iter().find(|(w, _)| w.id == window_id)
                {
                    if !info.on_vdisplay && !state.saved_rects.contains_key(&wid) {
                        state.saved_rects.insert(wid, cur_rect);
                    }
                }
            }
            let moved = unsafe {
                MacMoveResizeWindow(
                    wid,
                    vd_rect.x,
                    vd_rect.y,
                    vd_rect.w as i32,
                    vd_rect.h as i32,
                    true,
                )
            };
            if !moved {
                log::warn!(
                    "MacMoveResizeWindow failed for wid={wid} target=({},{},{}x{})",
                    vd_rect.x,
                    vd_rect.y,
                    vd_rect.w,
                    vd_rect.h
                );
                return vec![MobileVDisplayEvent::Error {
                    message: "Failed to move/resize macOS window".to_string(),
                }];
            }
            state.focused_window_id = Some(wid);
            vec![list_windows_locked(&state)]
        }
        MobileVDisplayCmd::ReturnWindow { window_id } => {
            let Ok(wid) = window_id.trim().parse::<u32>() else {
                return vec![MobileVDisplayEvent::Error {
                    message: "Invalid macOS window ID".to_string(),
                }];
            };
            let primary_rect = state.primary_rect.unwrap_or(DisplayRect {
                x: 0,
                y: 25,
                w: 1920,
                h: 1055,
            });
            let cur_rect = query_mac_windows(state.vdisplay_rect)
                .ok()
                .and_then(|list| {
                    list.into_iter()
                        .find(|(w, _)| w.id == window_id)
                        .map(|(_, r)| r)
                })
                .unwrap_or(DisplayRect {
                    x: primary_rect.x + 80,
                    y: primary_rect.y + 80,
                    w: 1000,
                    h: 700,
                });
            let target = state
                .saved_rects
                .remove(&wid)
                .map(|saved| clamp_rect_to_bounds(saved, primary_rect))
                .unwrap_or_else(|| fallback_primary_rect(cur_rect, primary_rect));
            unsafe {
                let _ = MacMoveResizeWindow(
                    wid,
                    target.x,
                    target.y,
                    target.w as i32,
                    target.h as i32,
                    false,
                );
            }
            if state.focused_window_id == Some(wid) {
                state.focused_window_id = None;
            }
            vec![list_windows_locked(&state)]
        }
    }
}

pub fn cleanup_all() {
    let mut state = match STATE.lock() {
        Ok(s) => s,
        Err(e) => e.into_inner(),
    };
    let _ = disable_locked(&mut state);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn should_skip_reconfigure_matches_active_size() {
        assert!(!should_skip_reconfigure(false, Some((752, 1032)), 752, 1032));
        assert!(!should_skip_reconfigure(true, None, 752, 1032));
        assert!(!should_skip_reconfigure(true, Some((1280, 752)), 752, 1032));
        assert!(should_skip_reconfigure(true, Some((752, 1032)), 752, 1032));
    }

    #[test]
    fn parse_raw_mac_windows_marks_windows_on_vdisplay() {
        let json = r#"[
            {"id":101,"app":"Terminal","title":"zsh","x":2060,"y":40,"w":720,"h":960},
            {"id":102,"app":"Chrome","title":"Docs","x":20,"y":30,"w":1200,"h":860}
        ]"#;
        let vd = DisplayRect {
            x: 2048,
            y: 25,
            w: 752,
            h: 1007,
        };
        let wins = parse_raw_mac_windows(json, Some(vd)).unwrap();
        assert_eq!(wins.len(), 2);
        assert_eq!(wins[0].0.id, "101");
        assert_eq!(wins[0].0.app, "Terminal");
        assert!(wins[0].0.on_vdisplay);
        assert_eq!(wins[1].0.id, "102");
        assert!(!wins[1].0.on_vdisplay);
    }
}
