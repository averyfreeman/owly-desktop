mod daemon_log;
mod manager;
mod socket;

use manager::{DesktopManager, DesktopRuntime, DesktopState};
use std::process::Command;
use std::sync::Mutex;
use tauri::menu::{AboutMetadataBuilder, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::{Manager, RunEvent, State, Wry};

struct GatewayVersionMenuItem(MenuItem<Wry>);

fn gateway_version_menu_label(version: Option<&str>) -> String {
    match version {
        Some(version) => format!("Gateway v{version}"),
        None => "Gateway: Not reported".to_owned(),
    }
}

#[tauri::command]
fn get_daemon_status(
    state: State<'_, DesktopState>,
    gateway_version_item: State<'_, GatewayVersionMenuItem>,
) -> DesktopRuntime {
    let mut manager = state
        .0
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let runtime = manager.runtime();
    let _ = gateway_version_item.0.set_text(gateway_version_menu_label(
        runtime.gateway_version.as_deref(),
    ));
    runtime
}

#[tauri::command]
fn request_pairing_code(state: State<'_, DesktopState>) -> Result<String, String> {
    state
        .0
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .request_pairing_code()
}

#[tauri::command]
fn get_keep_daemon_running(state: State<'_, DesktopState>) -> bool {
    state
        .0
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .keep_running()
}

#[tauri::command]
fn set_keep_daemon_running(
    keep_running: bool,
    state: State<'_, DesktopState>,
) -> Result<(), String> {
    state
        .0
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .set_keep_running(keep_running)
}

fn validate_external_http_url(raw: &str) -> Result<String, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("External URL must not be empty.".to_owned());
    }
    if trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err("External URL must not contain whitespace or control characters.".to_owned());
    }
    let rest = trimmed
        .strip_prefix("https://")
        .or_else(|| trimmed.strip_prefix("http://"))
        .or_else(|| {
            let lower = trimmed.to_ascii_lowercase();
            if lower.starts_with("https://") {
                Some(&trimmed["https://".len()..])
            } else if lower.starts_with("http://") {
                Some(&trimmed["http://".len()..])
            } else {
                None
            }
        })
        .ok_or_else(|| "Only http:// and https:// URLs can be opened externally.".to_owned())?;
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() {
        return Err("External URL must include a host.".to_owned());
    }
    Ok(trimmed.to_owned())
}

#[tauri::command]
fn open_external_url(url: String) -> Result<(), String> {
    let validated = validate_external_http_url(&url)?;

    #[cfg(target_os = "macos")]
    let mut command = {
        let mut cmd = Command::new("/usr/bin/open");
        cmd.arg(&validated);
        cmd
    };

    #[cfg(target_os = "linux")]
    let mut command = {
        let mut cmd = Command::new("xdg-open");
        cmd.arg(&validated);
        cmd
    };

    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        return Err("Opening external URLs is not supported on this platform.".to_owned());
    }

    #[cfg(any(target_os = "macos", target_os = "linux"))]
    {
        command
            .spawn()
            .map(|_| ())
            .map_err(|error| format!("Failed to open browser for {validated}: {error}"))
    }
}

fn build_desktop_menu(
    app: &tauri::App<Wry>,
    gateway_version: Option<&str>,
) -> tauri::Result<(Menu<Wry>, MenuItem<Wry>)> {
    let desktop_version = format!("v{}", env!("CARGO_PKG_VERSION"));
    let about_text = format!("About Owly Desktop {desktop_version}");
    let about_metadata = AboutMetadataBuilder::new()
        .name(Some("Owly Desktop"))
        .version(Some(desktop_version))
        .build();
    let about_item = PredefinedMenuItem::about(app, Some(&about_text), Some(about_metadata))?;
    let separator_before_gateway = PredefinedMenuItem::separator(app)?;
    let gateway_version_item = MenuItem::with_id(
        app,
        "gateway-version",
        gateway_version_menu_label(gateway_version),
        false,
        None::<&str>,
    )?;
    let separator_before_quit = PredefinedMenuItem::separator(app)?;
    let quit_item = PredefinedMenuItem::quit(app, Some("Quit Owly"))?;
    let app_menu = Submenu::with_items(
        app,
        "Owly",
        true,
        &[
            &about_item,
            &separator_before_gateway,
            &gateway_version_item,
            &separator_before_quit,
            &quit_item,
        ],
    )?;

    let undo_item = PredefinedMenuItem::undo(app, None)?;
    let redo_item = PredefinedMenuItem::redo(app, None)?;
    let edit_sep = PredefinedMenuItem::separator(app)?;
    let cut_item = PredefinedMenuItem::cut(app, None)?;
    let copy_item = PredefinedMenuItem::copy(app, None)?;
    let paste_item = PredefinedMenuItem::paste(app, None)?;
    let select_all_item = PredefinedMenuItem::select_all(app, None)?;
    let edit_menu = Submenu::with_items(
        app,
        "Edit",
        true,
        &[
            &undo_item,
            &redo_item,
            &edit_sep,
            &cut_item,
            &copy_item,
            &paste_item,
            &select_all_item,
        ],
    )?;

    let minimize_item = PredefinedMenuItem::minimize(app, None)?;
    let maximize_item = PredefinedMenuItem::maximize(app, None)?;
    let window_sep = PredefinedMenuItem::separator(app)?;
    let close_window_item = PredefinedMenuItem::close_window(app, None)?;
    let window_menu = Submenu::with_items(
        app,
        "Window",
        true,
        &[
            &minimize_item,
            &maximize_item,
            &window_sep,
            &close_window_item,
        ],
    )?;

    let menu = Menu::with_items(app, &[&app_menu, &edit_menu, &window_menu])?;
    Ok((menu, gateway_version_item))
}

fn main() {
    let app = tauri::Builder::default()
        .setup(|app| {
            let mut manager = DesktopManager::initialize(app.handle())
                .unwrap_or_else(DesktopManager::unavailable);
            let initial_runtime = manager.runtime();
            let (menu, gateway_version_item) =
                build_desktop_menu(app, initial_runtime.gateway_version.as_deref())?;
            app.set_menu(menu)?;

            app.manage(DesktopState(Mutex::new(manager)));
            app.manage(GatewayVersionMenuItem(gateway_version_item));
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_daemon_status,
            request_pairing_code,
            get_keep_daemon_running,
            set_keep_daemon_running,
            open_external_url
        ])
        .build(tauri::generate_context!())
        .expect("failed to build Owly desktop application");

    app.run(|app_handle, event| match event {
        RunEvent::ExitRequested { api, .. } => {
            let state = app_handle.state::<DesktopState>();
            let mut manager = state
                .0
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if manager.exit_is_allowed() {
                return;
            }

            api.prevent_exit();
            match manager.begin_exit() {
                Ok(()) => app_handle.exit(0),
                Err(error) => {
                    eprintln!(
                        "could not cleanly stop the managed Owly daemon during quit: {error}"
                    );
                    manager.set_error(error);
                    manager.allow_forced_exit();
                    app_handle.exit(1);
                }
            }
        }
        // Some native quit routes reach event-loop teardown without a usable
        // exit-request callback. Stop an owned daemon as a final cleanup path.
        RunEvent::Exit => {
            let state = app_handle.state::<DesktopState>();
            let mut manager = state
                .0
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if !manager.exit_is_allowed()
                && let Err(error) = manager.begin_exit()
            {
                eprintln!("could not stop the managed Owly daemon during app exit: {error}");
            }
        }
        _ => {}
    });
}

#[cfg(test)]
mod tests {
    use super::{gateway_version_menu_label, validate_external_http_url};

    #[test]
    fn about_menu_reports_desktop_gateway_version_or_fallback() {
        assert_eq!(gateway_version_menu_label(Some("0.2.2")), "Gateway v0.2.2");
        assert_eq!(gateway_version_menu_label(None), "Gateway: Not reported");
    }

    #[test]
    fn external_url_validator_allows_only_clean_http_and_https_urls() {
        assert_eq!(
            validate_external_http_url("https://auth.openai.com/codex/device").unwrap(),
            "https://auth.openai.com/codex/device"
        );
        assert_eq!(
            validate_external_http_url("  http://127.0.0.1:8080/callback  ").unwrap(),
            "http://127.0.0.1:8080/callback"
        );
        assert!(validate_external_http_url("").is_err());
        assert!(validate_external_http_url("https://").is_err());
        assert!(validate_external_http_url("file:///etc/passwd").is_err());
        assert!(validate_external_http_url("javascript:alert(1)").is_err());
        assert!(validate_external_http_url("-a Calculator").is_err());
        assert!(validate_external_http_url("https://auth.openai.com/codex\n--flag").is_err());
        assert!(validate_external_http_url("https://auth.openai.com/codex device").is_err());
    }
}
