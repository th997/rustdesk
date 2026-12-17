use crate::mobile_vdisplay::{
    clamp_rect_to_bounds, fallback_primary_rect, sanitize_resolution, DisplayRect,
    MobileVDisplayCmd, MobileVDisplayEvent, RemoteWindowInfo,
};
use hbb_common::log;
use std::{
    collections::HashMap,
    process::Command,
    sync::Mutex,
    thread,
    time::Duration,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct XrandrOutput {
    pub name: String,
    pub connected: bool,
    pub primary: bool,
    pub active_rect: Option<DisplayRect>,
}

#[derive(Default)]
struct LinuxVDisplayState {
    active: bool,
    output: Option<String>,
    mode_name: Option<String>,
    vdisplay_rect: Option<DisplayRect>,
    primary_rect: Option<DisplayRect>,
    display_index: i32,
    focused_window_id: Option<String>,
    saved_rects: HashMap<String, DisplayRect>,
}

pub fn should_skip_reconfigure(
    active: bool,
    current_rect: Option<DisplayRect>,
    target_w: u32,
    target_h: u32,
) -> bool {
    active && current_rect.map_or(false, |r| r.w == target_w && r.h == target_h)
}

lazy_static::lazy_static! {
    static ref STATE: Mutex<LinuxVDisplayState> = Mutex::new(LinuxVDisplayState::default());
}

fn run_cmd(bin: &str, args: &[&str]) -> Result<String, String> {
    let mut cmd = Command::new(bin);
    cmd.args(args);
    if std::env::var_os("DISPLAY").is_none() {
        cmd.env("DISPLAY", ":0");
    }
    let out = cmd
        .output()
        .map_err(|e| format!("Failed to execute {bin}: {e}"))?;
    if out.status.success() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else {
        let stderr = String::from_utf8_lossy(&out.stderr);
        let stdout = String::from_utf8_lossy(&out.stdout);
        Err(format!(
            "{bin} {:?} exited {}: {} {}",
            args,
            out.status,
            stderr.trim(),
            stdout.trim()
        ))
    }
}

fn run_cmd_allow_err(bin: &str, args: &[&str]) {
    if let Err(e) = run_cmd(bin, args) {
        log::debug!("Ignored command error: {e}");
    }
}

fn parse_geom_token(token: &str) -> Option<DisplayRect> {
    let (wh, xy) = token.split_once('+')?;
    let (w_str, h_str) = wh.split_once('x')?;
    let (x_str, y_str) = xy.split_once('+')?;
    Some(DisplayRect {
        x: x_str.parse().ok()?,
        y: y_str.parse().ok()?,
        w: w_str.parse().ok()?,
        h: h_str.parse().ok()?,
    })
}

pub fn parse_xrandr_outputs(raw: &str) -> Vec<XrandrOutput> {
    let mut outputs = Vec::new();
    for line in raw.lines() {
        if line.starts_with(' ') || line.starts_with('\t') || line.starts_with("Screen ") {
            continue;
        }
        let mut parts = line.split_whitespace();
        let Some(name) = parts.next() else {
            continue;
        };
        let Some(conn_state) = parts.next() else {
            continue;
        };
        if conn_state != "connected" && conn_state != "disconnected" {
            continue;
        }
        let connected = conn_state == "connected";
        let mut primary = false;
        let mut active_rect = None;
        for tok in parts {
            if tok == "primary" {
                primary = true;
            } else if active_rect.is_none() {
                active_rect = parse_geom_token(tok);
            }
        }
        outputs.push(XrandrOutput {
            name: name.to_string(),
            connected,
            primary,
            active_rect,
        });
    }
    outputs
}

pub fn output_has_mode(raw: &str, output_name: &str, mode_name: &str) -> bool {
    let mut in_output = false;
    for line in raw.lines() {
        if line.starts_with("Screen ") {
            in_output = false;
            continue;
        }
        if !line.starts_with(' ') && !line.starts_with('\t') {
            in_output = line.split_whitespace().next() == Some(output_name);
        } else if in_output && line.split_whitespace().next() == Some(mode_name) {
            return true;
        }
    }
    false
}

/// Returns (virtual_output, primary_output, primary_rect).
pub fn pick_virtual_and_primary(
    outputs: &[XrandrOutput],
    active_output: Option<&str>,
) -> Option<(String, String, Option<DisplayRect>)> {
    let primary = outputs
        .iter()
        .find(|o| o.connected && o.primary && o.active_rect.is_some())
        .or_else(|| outputs.iter().find(|o| o.connected && o.active_rect.is_some()))?;

    let vout = if let Some(active) = active_output {
        outputs
            .iter()
            .find(|o| o.name == active && o.connected && o.name != primary.name)
    } else {
        outputs
            .iter()
            .filter(|o| {
                o.connected
                    && !o.primary
                    && o.name != primary.name
                    && o.active_rect.is_none()
            })
            .max_by_key(|o| {
                if o.name.starts_with("VIRTUAL") {
                    2u8
                } else {
                    1u8
                }
            })
    }?;

    Some((vout.name.clone(), primary.name.clone(), primary.active_rect))
}

pub fn parse_cvt_modeline(raw: &str, mode_name: &str) -> Option<Vec<String>> {
    for line in raw.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("Modeline ") {
            let mut tokens = Vec::new();
            let rest = rest.trim_start();
            let after_quote = if let Some(stripped) = rest.strip_prefix('"') {
                match stripped.split_once('"') {
                    Some((_quoted, after)) => after,
                    None => continue,
                }
            } else {
                match rest.split_once(char::is_whitespace) {
                    Some((_name, after)) => after,
                    None => continue,
                }
            };
            tokens.push(mode_name.to_string());
            tokens.extend(after_quote.split_whitespace().map(|s| s.to_string()));
            if tokens.len() >= 10 {
                return Some(tokens);
            }
        }
    }
    None
}

fn normalize_x11_win_id(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let hex = trimmed
        .strip_prefix("0x")
        .or_else(|| trimmed.strip_prefix("0X"))?;
    if hex.is_empty() || hex.len() > 16 || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let val = u64::from_str_radix(hex, 16).ok()?;
    Some(format!("0x{:08x}", val))
}

fn is_ignored_window(wm_class: &str, title: &str) -> bool {
    let cls = wm_class.to_ascii_lowercase();
    let t = title.to_ascii_lowercase();
    let ignored_classes = [
        "nemo-desktop",
        "nautilus-desktop",
        "pcmanfm-desktop",
        "xfdesktop",
        "gnome-shell",
        "plasmashell",
        "cinnamon",
        "polybar",
        "waybar",
        "plank",
        "docky",
        "cairo-dock",
        "xfce4-panel",
        "mate-panel",
        "rustdesk",
    ];
    if ignored_classes.iter().any(|c| cls.contains(c)) {
        return true;
    }
    t == "desktop" || t.is_empty()
}

fn friendly_app_name(wm_class: &str) -> String {
    if let Some((_, right)) = wm_class.rsplit_once('.') {
        if !right.is_empty() {
            return right.to_string();
        }
    }
    wm_class.to_string()
}

pub fn parse_wmctrl_windows(
    raw: &str,
    vdisplay: Option<DisplayRect>,
    active_win_id: Option<&str>,
) -> Vec<(RemoteWindowInfo, DisplayRect)> {
    let active_norm = active_win_id.and_then(normalize_x11_win_id);
    let mut result = Vec::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        // Format: <win_id> <desktop> <x> <y> <w> <h> <wm_class> <host> <title...>
        let mut fields: Vec<&str> = Vec::with_capacity(9);
        let mut rest = trimmed;
        for _ in 0..8 {
            let Some(idx) = rest.find(char::is_whitespace) else {
                break;
            };
            let (tok, tail) = rest.split_at(idx);
            fields.push(tok);
            rest = tail.trim_start();
        }
        if fields.len() < 8 {
            continue;
        }
        let Some(id) = normalize_x11_win_id(fields[0]) else {
            continue;
        };
        let Ok(desktop) = fields[1].parse::<i32>() else {
            continue;
        };
        if desktop < 0 {
            continue;
        }
        let (Ok(x), Ok(y), Ok(w), Ok(h)) = (
            fields[2].parse::<i32>(),
            fields[3].parse::<i32>(),
            fields[4].parse::<i32>(),
            fields[5].parse::<i32>(),
        ) else {
            continue;
        };
        if w < 50 || h < 50 {
            continue;
        }
        let wm_class = fields[6];
        let title = rest.trim();
        if is_ignored_window(wm_class, title) {
            continue;
        }
        let rect = DisplayRect {
            x,
            y,
            w: w as u32,
            h: h as u32,
        };
        let on_vdisplay = vdisplay.map_or(false, |vd| vd.contains_center(rect));
        let focused = active_norm.as_deref() == Some(id.as_str());
        result.push((
            RemoteWindowInfo {
                id,
                app: friendly_app_name(wm_class),
                title: title.to_string(),
                on_vdisplay,
                focused,
            },
            rect,
        ));
    }
    result
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct WindowWmState {
    pub hidden: bool,
    pub maximized_vert: bool,
    pub maximized_horz: bool,
    pub fullscreen: bool,
}

impl WindowWmState {
    pub fn is_maximized(&self) -> bool {
        self.maximized_vert && self.maximized_horz
    }

    pub fn needs_unmaximize(&self) -> bool {
        self.maximized_vert || self.maximized_horz || self.fullscreen
    }
}

pub fn parse_wm_state(raw: &str) -> WindowWmState {
    WindowWmState {
        hidden: raw.contains("_NET_WM_STATE_HIDDEN"),
        maximized_vert: raw.contains("_NET_WM_STATE_MAXIMIZED_VERT"),
        maximized_horz: raw.contains("_NET_WM_STATE_MAXIMIZED_HORZ"),
        fullscreen: raw.contains("_NET_WM_STATE_FULLSCREEN"),
    }
}

fn query_window_wm_state(window_id: &str) -> Option<WindowWmState> {
    run_cmd("xprop", &["-id", window_id, "_NET_WM_STATE"])
        .ok()
        .map(|s| parse_wm_state(&s))
}

pub fn window_is_on_vdisplay(win_rect: Option<DisplayRect>, vd_rect: DisplayRect) -> bool {
    win_rect.map_or(false, |r| {
        vd_rect.contains_center(r)
            || (r.x >= vd_rect.x && r.x < vd_rect.x.saturating_add(vd_rect.w as i32))
    })
}

fn query_active_window_id() -> Option<String> {
    let out = run_cmd("xprop", &["-root", "_NET_ACTIVE_WINDOW"]).ok()?;
    let hex_part = out.rsplit_once('#')?.1.trim();
    normalize_x11_win_id(hex_part)
}

pub fn parse_xwininfo_rect(raw: &str) -> Option<DisplayRect> {
    let mut x = None;
    let mut y = None;
    let mut w = None;
    let mut h = None;
    for line in raw.lines() {
        let trimmed = line.trim();
        if let Some(val) = trimmed.strip_prefix("Absolute upper-left X:") {
            x = val.trim().parse::<i32>().ok();
        } else if let Some(val) = trimmed.strip_prefix("Absolute upper-left Y:") {
            y = val.trim().parse::<i32>().ok();
        } else if let Some(val) = trimmed.strip_prefix("Width:") {
            w = val.trim().parse::<u32>().ok();
        } else if let Some(val) = trimmed.strip_prefix("Height:") {
            h = val.trim().parse::<u32>().ok();
        }
    }
    let w = w?;
    let h = h?;
    if w == 0 || h == 0 {
        return None;
    }
    Some(DisplayRect {
        x: x?,
        y: y?,
        w,
        h,
    })
}

fn query_window_rect(window_id: &str) -> Option<DisplayRect> {
    run_cmd("xwininfo", &["-id", window_id])
        .ok()
        .and_then(|s| parse_xwininfo_rect(&s))
}

fn list_wmctrl_windows_accurate(
    vdisplay: Option<DisplayRect>,
    active_win_id: Option<&str>,
) -> Result<Vec<(RemoteWindowInfo, DisplayRect)>, String> {
    let raw = match run_cmd("wmctrl", &["-lGx"]) {
        Ok(out) => out,
        Err(e) if e.contains("BadWindow") => {
            thread::sleep(Duration::from_millis(40));
            run_cmd("wmctrl", &["-lGx"])?
        }
        Err(e) => return Err(e),
    };
    let mut windows = parse_wmctrl_windows(&raw, vdisplay, active_win_id);
    for (info, rect) in &mut windows {
        if let Some(accurate) = query_window_rect(&info.id) {
            *rect = accurate;
            info.on_vdisplay = vdisplay.map_or(false, |vd| vd.contains_center(accurate));
        }
    }
    Ok(windows)
}

pub fn parse_stacking_window_ids(raw: &str) -> Vec<String> {
    let Some((_, tail)) = raw.split_once('#') else {
        return Vec::new();
    };
    tail.split(',')
        .filter_map(normalize_x11_win_id)
        .collect()
}

fn query_stacking_window_ids() -> Vec<String> {
    run_cmd("xprop", &["-root", "_NET_CLIENT_LIST_STACKING"])
        .map(|s| parse_stacking_window_ids(&s))
        .unwrap_or_default()
}

pub fn pick_auto_focus_window(
    windows: &[(RemoteWindowInfo, DisplayRect)],
    active_id: Option<&str>,
    stacking_ids: &[String],
) -> Option<(String, DisplayRect)> {
    if let Some(active) = active_id.and_then(normalize_x11_win_id) {
        if let Some((info, rect)) = windows.iter().find(|(w, _)| w.id == active) {
            return Some((info.id.clone(), *rect));
        }
    }
    for sid in stacking_ids.iter().rev() {
        if let Some((info, rect)) = windows.iter().find(|(w, _)| &w.id == sid) {
            return Some((info.id.clone(), *rect));
        }
    }
    windows.last().map(|(info, rect)| (info.id.clone(), *rect))
}

pub fn is_supported() -> bool {
    if crate::platform::current_is_wayland() {
        return false;
    }
    let state = match STATE.lock() {
        Ok(s) => s,
        Err(e) => e.into_inner(),
    };
    let active_output = state.output.clone();
    drop(state);

    let Ok(xrandr_out) = run_cmd("xrandr", &["--query"]) else {
        return false;
    };
    let outputs = parse_xrandr_outputs(&xrandr_out);
    if pick_virtual_and_primary(&outputs, active_output.as_deref()).is_none() {
        return false;
    }
    // Check wmctrl exists so app-window listing works cleanly.
    Command::new("wmctrl")
        .arg("--version")
        .output()
        .map_or(false, |o| o.status.success())
}

pub fn build_nvidia_primary_metamode(primary: &str, primary_rect: DisplayRect) -> String {
    format!(
        "{primary}: nvidia-auto-select @{pw}x{ph} +{px}+{py} {{ViewPortIn={pw}x{ph}, ViewPortOut={pw}x{ph}+0+0, ForceCompositionPipeline=On}}",
        pw = primary_rect.w,
        ph = primary_rect.h,
        px = primary_rect.x,
        py = primary_rect.y,
    )
}

fn ensure_nvidia_capture_pipeline(primary: &str, primary_rect: Option<DisplayRect>) {
    run_cmd_allow_err("nvidia-settings", &["-a", "AllowFlipping=0"]);
    let Ok(cur) = run_cmd("nvidia-settings", &["-t", "-q", "CurrentMetaMode"]) else {
        return;
    };
    if cur.contains("ForceCompositionPipeline=On") {
        return;
    }
    if let Some(pr) = primary_rect {
        let mm = build_nvidia_primary_metamode(primary, pr);
        run_cmd_allow_err(
            "nvidia-settings",
            &["--assign", &format!("CurrentMetaMode={mm}")],
        );
        thread::sleep(Duration::from_millis(100));
    }
}

fn find_display_in_service(output_name: &str, w: u32, h: u32) -> Option<(usize, DisplayRect)> {
    let displays = crate::display_service::try_get_displays().ok()?;
    for (idx, d) in displays.iter().enumerate() {
        if d.name() == output_name && d.width() == w as usize && d.height() == h as usize {
            let (ox, oy) = d.origin();
            return Some((
                idx,
                DisplayRect {
                    x: ox,
                    y: oy,
                    w,
                    h,
                },
            ));
        }
    }
    for (idx, d) in displays.iter().enumerate() {
        if !d.is_primary() && d.width() == w as usize && d.height() == h as usize {
            let (ox, oy) = d.origin();
            return Some((
                idx,
                DisplayRect {
                    x: ox,
                    y: oy,
                    w,
                    h,
                },
            ));
        }
    }
    None
}

fn move_and_fit_window(window_id: &str, rect: DisplayRect, maximize_and_focus: bool) {
    let geom = format!("0,{},{},{},{}", rect.x, rect.y, rect.w, rect.h);
    let wm_state = query_window_wm_state(window_id);
    if maximize_and_focus && wm_state.map_or(false, |s| s.hidden) {
        // Activate minimized windows before moving so the WM restores them first.
        run_cmd_allow_err("wmctrl", &["-i", "-a", window_id]);
    }
    if wm_state.map_or(true, |s| s.needs_unmaximize()) {
        run_cmd_allow_err(
            "wmctrl",
            &[
                "-i",
                "-r",
                window_id,
                "-b",
                "remove,maximized_vert,maximized_horz,fullscreen",
            ],
        );
        thread::sleep(Duration::from_millis(30));
    }
    run_cmd_allow_err("wmctrl", &["-i", "-r", window_id, "-e", &geom]);
    if maximize_and_focus {
        thread::sleep(Duration::from_millis(15));
        run_cmd_allow_err(
            "wmctrl",
            &[
                "-i",
                "-r",
                window_id,
                "-b",
                "add,maximized_vert,maximized_horz",
            ],
        );
        thread::sleep(Duration::from_millis(20));
        run_cmd_allow_err("wmctrl", &["-i", "-a", window_id]);
    }
}

fn move_windows_back_to_primary(state: &mut LinuxVDisplayState) {
    let Some(primary_rect) = state.primary_rect else {
        state.saved_rects.clear();
        state.focused_window_id = None;
        return;
    };
    let active_norm = query_active_window_id();
    let current_windows =
        list_wmctrl_windows_accurate(state.vdisplay_rect, active_norm.as_deref())
            .unwrap_or_default();

    let mut to_restore: HashMap<String, DisplayRect> = HashMap::new();
    for (win, cur_rect) in &current_windows {
        if win.on_vdisplay || state.saved_rects.contains_key(&win.id) {
            let target = state
                .saved_rects
                .get(&win.id)
                .copied()
                .map(|saved| clamp_rect_to_bounds(saved, primary_rect))
                .unwrap_or_else(|| fallback_primary_rect(*cur_rect, primary_rect));
            to_restore.insert(win.id.clone(), target);
        }
    }
    for (id, saved) in state.saved_rects.drain() {
        to_restore
            .entry(id)
            .or_insert_with(|| clamp_rect_to_bounds(saved, primary_rect));
    }
    for (id, target) in to_restore {
        move_and_fit_window(&id, target, false);
    }
    state.focused_window_id = None;
}

fn enable_or_resize_locked(
    state: &mut LinuxVDisplayState,
    raw_w: u32,
    raw_h: u32,
) -> Vec<MobileVDisplayEvent> {
    let (w, h) = match sanitize_resolution(raw_w, raw_h) {
        Ok(res) => res,
        Err(msg) => return vec![MobileVDisplayEvent::Error { message: msg }],
    };

    if should_skip_reconfigure(state.active, state.vdisplay_rect, w, h) {
        if let Some(output) = state.output.clone() {
            return vec![
                MobileVDisplayEvent::VdisplayState {
                    active: true,
                    display_index: state.display_index,
                    width: w,
                    height: h,
                    output,
                    error: None,
                },
                list_windows_locked(state),
            ];
        }
    }

    let was_active = state.active;
    let initial_candidate = if !was_active {
        let active_norm = query_active_window_id();
        let stacking_ids = query_stacking_window_ids();
        list_wmctrl_windows_accurate(None, active_norm.as_deref())
            .ok()
            .and_then(|wins| {
                pick_auto_focus_window(&wins, active_norm.as_deref(), &stacking_ids)
            })
    } else {
        None
    };

    let xrandr_out = match run_cmd("xrandr", &["--query"]) {
        Ok(s) => s,
        Err(e) => return vec![MobileVDisplayEvent::Error { message: e }],
    };
    let outputs = parse_xrandr_outputs(&xrandr_out);
    let Some((vout, primary, primary_rect)) =
        pick_virtual_and_primary(&outputs, state.output.as_deref())
    else {
        return vec![MobileVDisplayEvent::Error {
            message: "No available virtual X11 output found".to_string(),
        }];
    };

    let mode_name = format!("rdesk_vd_{w}x{h}");
    if !output_has_mode(&xrandr_out, &vout, &mode_name) {
        let cvt_out = run_cmd("cvt", &["-r", &w.to_string(), &h.to_string(), "60"])
            .or_else(|_| run_cmd("cvt", &[&w.to_string(), &h.to_string(), "60"]));
        let modeline_args = match cvt_out
            .ok()
            .and_then(|raw| parse_cvt_modeline(&raw, &mode_name))
        {
            Some(args) => args,
            None => {
                return vec![MobileVDisplayEvent::Error {
                    message: format!("Failed to compute modeline for {w}x{h}"),
                }];
            }
        };

        let arg_refs: Vec<&str> = modeline_args.iter().map(|s| s.as_str()).collect();
        let mut newmode_args = vec!["--newmode"];
        newmode_args.extend(arg_refs);
        if let Err(e) = run_cmd("xrandr", &newmode_args) {
            if !e.contains("already exists") && !e.contains("BadName") {
                return vec![MobileVDisplayEvent::Error { message: e }];
            }
        }

        if let Err(e) = run_cmd("xrandr", &["--addmode", &vout, &mode_name]) {
            let mode_present = run_cmd("xrandr", &["--query"])
                .map(|raw| output_has_mode(&raw, &vout, &mode_name))
                .unwrap_or(false);
            if !mode_present && !e.contains("already exists") {
                return vec![MobileVDisplayEvent::Error { message: e }];
            }
        }
    }

    if !was_active {
        ensure_nvidia_capture_pipeline(&primary, primary_rect);
    }

    if let Err(e) = run_cmd(
        "xrandr",
        &["--output", &vout, "--mode", &mode_name, "--right-of", &primary],
    ) {
        return vec![MobileVDisplayEvent::Error { message: e }];
    }

    let mut found = None;
    for _ in 0..20 {
        if let Some((idx, rect)) = find_display_in_service(&vout, w, h) {
            found = Some((idx, rect));
            break;
        }
        thread::sleep(Duration::from_millis(100));
    }

    let Some((idx, rect)) = found else {
        return vec![MobileVDisplayEvent::Error {
            message: format!("Virtual display {vout} did not become active at {w}x{h}"),
        }];
    };

    state.active = true;
    state.output = Some(vout.clone());
    state.mode_name = Some(mode_name);
    state.vdisplay_rect = Some(rect);
    if let Some(pr) = primary_rect {
        state.primary_rect = Some(pr);
    }
    state.display_index = idx as i32;

    if let Err(e) = crate::display_service::check_displays_changed() {
        log::debug!("check_displays_changed after vdisplay enable: {e}");
    }

    if !was_active {
        // Give the window manager a brief moment after RandR mode change before relocating.
        thread::sleep(Duration::from_millis(120));
        if let Some((win_id, orig_rect)) = initial_candidate {
            state.saved_rects.entry(win_id.clone()).or_insert(orig_rect);
            move_and_fit_window(&win_id, rect, true);
            state.focused_window_id = Some(win_id);
        }
    } else if let Some(win_id) = state.focused_window_id.clone() {
        let cur_rect = query_window_rect(&win_id);
        let wm_state = query_window_wm_state(&win_id);
        if window_is_on_vdisplay(cur_rect, rect) {
            if !wm_state.map_or(false, |s| s.is_maximized()) {
                run_cmd_allow_err(
                    "wmctrl",
                    &[
                        "-i",
                        "-r",
                        &win_id,
                        "-b",
                        "add,maximized_vert,maximized_horz",
                    ],
                );
            }
            if query_active_window_id().as_deref() != Some(win_id.as_str()) {
                run_cmd_allow_err("wmctrl", &["-i", "-a", &win_id]);
            }
        } else {
            move_and_fit_window(&win_id, rect, true);
        }
    }

    vec![
        MobileVDisplayEvent::VdisplayState {
            active: true,
            display_index: idx as i32,
            width: w,
            height: h,
            output: vout,
            error: None,
        },
        list_windows_locked(state),
    ]
}

fn list_windows_locked(state: &LinuxVDisplayState) -> MobileVDisplayEvent {
    let active_norm = query_active_window_id();
    let windows: Vec<RemoteWindowInfo> =
        match list_wmctrl_windows_accurate(state.vdisplay_rect, active_norm.as_deref()) {
            Ok(list) => list.into_iter().map(|(w, _)| w).collect(),
            Err(e) => return MobileVDisplayEvent::Error { message: e },
        };
    MobileVDisplayEvent::WindowList {
        windows,
        focused_window_id: state.focused_window_id.clone(),
    }
}

fn disable_locked(state: &mut LinuxVDisplayState) -> MobileVDisplayEvent {
    if !state.active && state.output.is_none() {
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

    if let Some(vout) = state.output.take() {
        run_cmd_allow_err("xrandr", &["--output", &vout, "--off"]);
    }

    state.active = false;
    state.mode_name = None;
    state.vdisplay_rect = None;
    state.display_index = -1;
    state.saved_rects.clear();
    state.focused_window_id = None;

    if let Err(e) = crate::display_service::check_displays_changed() {
        log::debug!("check_displays_changed after vdisplay disable: {e}");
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
            let Some(norm_id) = normalize_x11_win_id(&window_id) else {
                return vec![MobileVDisplayEvent::Error {
                    message: "Invalid window ID".to_string(),
                }];
            };
            let mut already_on_vdisplay = false;
            let active_norm = query_active_window_id();
            if let Ok(parsed) =
                list_wmctrl_windows_accurate(Some(vd_rect), active_norm.as_deref())
            {
                if let Some((info, cur_rect)) = parsed.into_iter().find(|(w, _)| w.id == norm_id) {
                    already_on_vdisplay = info.on_vdisplay;
                    if !info.on_vdisplay && !state.saved_rects.contains_key(&norm_id) {
                        state.saved_rects.insert(norm_id.clone(), cur_rect);
                    }
                }
            }
            if already_on_vdisplay {
                let wm_state = query_window_wm_state(&norm_id);
                if !wm_state.map_or(false, |s| s.is_maximized()) {
                    run_cmd_allow_err(
                        "wmctrl",
                        &[
                            "-i",
                            "-r",
                            &norm_id,
                            "-b",
                            "add,maximized_vert,maximized_horz",
                        ],
                    );
                }
                run_cmd_allow_err("wmctrl", &["-i", "-a", &norm_id]);
            } else {
                move_and_fit_window(&norm_id, vd_rect, true);
            }
            state.focused_window_id = Some(norm_id);
            vec![list_windows_locked(&state)]
        }
        MobileVDisplayCmd::ReturnWindow { window_id } => {
            let Some(norm_id) = normalize_x11_win_id(&window_id) else {
                return vec![MobileVDisplayEvent::Error {
                    message: "Invalid window ID".to_string(),
                }];
            };
            let primary_rect = state.primary_rect.unwrap_or(DisplayRect {
                x: 0,
                y: 0,
                w: 1920,
                h: 1080,
            });
            let active_norm = query_active_window_id();
            let cur_rect =
                list_wmctrl_windows_accurate(state.vdisplay_rect, active_norm.as_deref())
                    .ok()
                    .and_then(|list| {
                        list.into_iter()
                            .find(|(w, _)| w.id == norm_id)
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
                .remove(&norm_id)
                .map(|saved| clamp_rect_to_bounds(saved, primary_rect))
                .unwrap_or_else(|| fallback_primary_rect(cur_rect, primary_rect));
            move_and_fit_window(&norm_id, target, false);
            if state.focused_window_id.as_deref() == Some(norm_id.as_str()) {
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
    fn parse_xrandr_and_pick_inactive_virtual_output() {
        let sample = "\
Screen 0: minimum 8 x 8, current 1920 x 1080, maximum 32767 x 32767
HDMI-0 connected (normal left inverted right x axis y axis)
   1920x1080     60.00 +
DP-0 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 477mm x 268mm
   1920x1080     60.00*+
DP-1 disconnected (normal left inverted right x axis y axis)
";
        let outputs = parse_xrandr_outputs(sample);
        assert_eq!(outputs.len(), 3);
        let picked = pick_virtual_and_primary(&outputs, None);
        assert_eq!(
            picked,
            Some((
                "HDMI-0".to_string(),
                "DP-0".to_string(),
                Some(DisplayRect {
                    x: 0,
                    y: 0,
                    w: 1920,
                    h: 1080
                })
            ))
        );
    }

    #[test]
    fn does_not_hijack_active_physical_second_monitor() {
        let sample = "\
Screen 0: minimum 8 x 8, current 3840 x 1080, maximum 32767 x 32767
HDMI-0 connected 1920x1080+1920+0 (normal left inverted right x axis y axis)
DP-0 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis)
";
        let outputs = parse_xrandr_outputs(sample);
        assert_eq!(pick_virtual_and_primary(&outputs, None), None);
        assert!(pick_virtual_and_primary(&outputs, Some("HDMI-0")).is_some());
    }

    #[test]
    fn parse_cvt_modeline_replaces_quoted_name() {
        let cvt = "# 720x1376 59.79 Hz (CVT) hsync: 84.66 kHz; pclk: 74.50 MHz\nModeline \"720x1376R\"   74.50  720 768 800 880  1376 1379 1389 1416 +hsync -vsync\n";
        let args = parse_cvt_modeline(cvt, "rdesk_vd_720x1376").unwrap();
        assert_eq!(args[0], "rdesk_vd_720x1376");
        assert_eq!(args[1], "74.50");
        assert_eq!(args.last().map(String::as_str), Some("-vsync"));
    }

    #[test]
    fn parse_wmctrl_filters_desktop_and_marks_vdisplay() {
        let raw = "\
0x02e00003  0 0    0    1920 1050 nemo-desktop.Nemo-desktop  th-pc Desktop
0x04800006  0 1920 0    720  1376 gnome-terminal-server.Gnome-terminal  th-pc Terminal
0x0360001d  0 100  100  1200 800  google-chrome.Google-chrome  th-pc Chrome Docs
0x09000001 -1 0    0    1920 32   xfce4-panel.Xfce4-panel th-pc xfce4-panel
";
        let vd = Some(DisplayRect {
            x: 1920,
            y: 0,
            w: 720,
            h: 1376,
        });
        let wins = parse_wmctrl_windows(raw, vd, Some("0x4800006"));
        assert_eq!(wins.len(), 2);
        assert_eq!(wins[0].0.app, "Gnome-terminal");
        assert!(wins[0].0.on_vdisplay);
        assert!(wins[0].0.focused);
        assert_eq!(wins[1].0.app, "Google-chrome");
        assert!(!wins[1].0.on_vdisplay);
        assert!(!wins[1].0.focused);
    }

    #[test]
    fn stacking_order_and_auto_focus_picks_topmost_app() {
        let stacking = parse_stacking_window_ids(
            "_NET_CLIENT_LIST_STACKING(WINDOW): window id # 0x2e00003, 0x360001d, 0x420004c",
        );
        assert_eq!(stacking, vec!["0x02e00003", "0x0360001d", "0x0420004c"]);

        let windows = vec![
            (
                RemoteWindowInfo {
                    id: "0x0360001d".to_string(),
                    app: "Google-chrome".to_string(),
                    title: "Docs".to_string(),
                    on_vdisplay: false,
                    focused: false,
                },
                DisplayRect {
                    x: 0,
                    y: 0,
                    w: 1920,
                    h: 1050,
                },
            ),
            (
                RemoteWindowInfo {
                    id: "0x0420004c".to_string(),
                    app: "jetbrains-idea-ce".to_string(),
                    title: "IDE".to_string(),
                    on_vdisplay: false,
                    focused: false,
                },
                DisplayRect {
                    x: 10,
                    y: 10,
                    w: 1600,
                    h: 900,
                },
            ),
        ];

        // When active window is a filtered desktop/rustdesk window, falls back to topmost stacking app.
        let picked = pick_auto_focus_window(&windows, Some("0x2e00003"), &stacking);
        assert_eq!(picked.as_ref().map(|(id, _)| id.as_str()), Some("0x0420004c"));

        // When active window is a normal user app, it wins even if not last in stacking.
        let picked_active = pick_auto_focus_window(&windows, Some("0x360001d"), &stacking);
        assert_eq!(
            picked_active.as_ref().map(|(id, _)| id.as_str()),
            Some("0x0360001d")
        );

        assert!(pick_auto_focus_window(&[], Some("0x360001d"), &stacking).is_none());
    }

    #[test]
    fn parse_xwininfo_rect_parses_absolute_geometry() {
        let sample = "\
xwininfo: Window id: 0x420004c \"filemanager-port\"

  Absolute upper-left X:  1920
  Absolute upper-left Y:  0
  Relative upper-left X:  1920
  Relative upper-left Y:  0
  Width: 752
  Height: 1080
  Depth: 24
  Map State: IsViewable
";
        assert_eq!(
            parse_xwininfo_rect(sample),
            Some(DisplayRect {
                x: 1920,
                y: 0,
                w: 752,
                h: 1080,
            })
        );
        assert_eq!(parse_xwininfo_rect("Width: 0\nHeight: 100\n"), None);
    }

    #[test]
    fn should_skip_reconfigure_matches_current_resolution() {
        let cur = Some(DisplayRect {
            x: 1920,
            y: 0,
            w: 752,
            h: 1080,
        });
        assert!(should_skip_reconfigure(true, cur, 752, 1080));
        assert!(!should_skip_reconfigure(false, cur, 752, 1080));
        assert!(!should_skip_reconfigure(true, cur, 1080, 752));
        assert!(!should_skip_reconfigure(true, None, 752, 1080));
    }

    #[test]
    fn output_has_mode_detects_existing_mode_only_on_target_output() {
        let sample = "\
Screen 0: minimum 8 x 8, current 1920 x 1080, maximum 32767 x 32767
HDMI-0 connected (normal left inverted right x axis y axis)
   1920x1080     60.00 +
   rdesk_vd_752x1032  59.88
DP-0 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis)
   1920x1080     60.00*+
";
        assert!(output_has_mode(sample, "HDMI-0", "rdesk_vd_752x1032"));
        assert!(!output_has_mode(sample, "DP-0", "rdesk_vd_752x1032"));
        assert!(!output_has_mode(sample, "HDMI-0", "rdesk_vd_720x1280"));
        assert!(output_has_mode(sample, "DP-0", "1920x1080"));
    }

    #[test]
    fn parse_wm_state_detects_maximized_fullscreen_and_hidden() {
        let max_hidden = "_NET_WM_STATE(ATOM) = _NET_WM_STATE_MAXIMIZED_HORZ, _NET_WM_STATE_MAXIMIZED_VERT, _NET_WM_STATE_HIDDEN";
        let state = parse_wm_state(max_hidden);
        assert!(state.hidden);
        assert!(state.is_maximized());
        assert!(state.needs_unmaximize());
        assert!(!state.fullscreen);

        let partial = "_NET_WM_STATE(ATOM) = _NET_WM_STATE_FULLSCREEN";
        let pstate = parse_wm_state(partial);
        assert!(!pstate.hidden);
        assert!(!pstate.is_maximized());
        assert!(pstate.fullscreen);
        assert!(pstate.needs_unmaximize());

        let normal = "_NET_WM_STATE(ATOM) = ";
        let nstate = parse_wm_state(normal);
        assert!(!nstate.hidden);
        assert!(!nstate.is_maximized());
        assert!(!nstate.needs_unmaximize());
    }

    #[test]
    fn window_is_on_vdisplay_handles_resized_vdisplay_bounds() {
        let resized_vd = DisplayRect {
            x: 1920,
            y: 0,
            w: 720,
            h: 1304,
        };
        let old_wide_win = DisplayRect {
            x: 1920,
            y: 0,
            w: 1500,
            h: 720,
        };
        assert!(window_is_on_vdisplay(Some(old_wide_win), resized_vd));

        let primary_win = DisplayRect {
            x: 0,
            y: 0,
            w: 1920,
            h: 1080,
        };
        assert!(!window_is_on_vdisplay(Some(primary_win), resized_vd));
        assert!(!window_is_on_vdisplay(None, resized_vd));
    }

    #[test]
    fn build_nvidia_primary_metamode_sets_force_composition_pipeline() {
        let pr = DisplayRect {
            x: 0,
            y: 0,
            w: 1920,
            h: 1080,
        };
        let mm = build_nvidia_primary_metamode("DP-0", pr);
        assert_eq!(
            mm,
            "DP-0: nvidia-auto-select @1920x1080 +0+0 {ViewPortIn=1920x1080, ViewPortOut=1920x1080+0+0, ForceCompositionPipeline=On}"
        );
    }
}
