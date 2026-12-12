use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::Stdio;

const MAX_DAEMON_LOG_BYTES: u64 = 5 * 1024 * 1024;

pub(crate) fn resolve_logs_dir() -> Option<PathBuf> {
    if let Some(config_dir) = std::env::var_os("OWLY_CONFIG_DIR")
        && !config_dir.is_empty()
    {
        return Some(PathBuf::from(config_dir).join("logs"));
    }
    std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".owly").join("logs"))
}

pub(crate) fn resolved_rust_log(env_override: Option<&str>, debug_build: bool) -> String {
    if let Some(raw) = env_override {
        let trimmed = raw.trim();
        if !trimmed.is_empty() {
            return trimmed.to_owned();
        }
    }
    let debug_toggle = std::env::var("OWLY_DEBUG_LOGS")
        .ok()
        .is_some_and(|v| matches!(v.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes"));
    if debug_build || debug_toggle {
        "owly=debug,owlyd=debug,info".to_owned()
    } else {
        "owly=info,owlyd=info,warn".to_owned()
    }
}

fn ensure_private_dir(dir: &Path) -> std::io::Result<()> {
    fs::create_dir_all(dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

pub(crate) fn rotate_if_oversized(log_path: &Path, max_bytes: u64) -> std::io::Result<()> {
    if let Ok(meta) = fs::metadata(log_path)
        && meta.len() >= max_bytes
    {
        let backup = log_path.with_extension("log.1");
        let _ = fs::remove_file(&backup);
        fs::rename(log_path, &backup)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&backup, fs::Permissions::from_mode(0o600));
        }
    }
    Ok(())
}

fn open_private_append(log_path: &Path) -> std::io::Result<File> {
    let mut opts = OpenOptions::new();
    opts.create(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let file = opts.open(log_path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(log_path, fs::Permissions::from_mode(0o600));
    }
    Ok(file)
}

pub(crate) fn open_daemon_stdio(
    logs_dir: &Path,
    rust_log: &str,
) -> std::io::Result<(Stdio, Stdio, PathBuf)> {
    ensure_private_dir(logs_dir)?;
    let log_path = logs_dir.join("daemon.log");
    rotate_if_oversized(&log_path, MAX_DAEMON_LOG_BYTES)?;

    let mut file = open_private_append(&log_path)?;
    let _ = writeln!(
        file,
        "INFO owly_desktop: starting desktop-managed daemon (RUST_LOG={rust_log})"
    );
    let stderr_file = file.try_clone()?;
    Ok((Stdio::from(file), Stdio::from(stderr_file), log_path))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[cfg(unix)]
    use std::os::unix::fs::PermissionsExt;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "owly-daemon-log-{name}-{}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn resolves_debug_and_release_rust_log_defaults() {
        assert_eq!(resolved_rust_log(Some("owly=trace"), false), "owly=trace");
        assert_eq!(resolved_rust_log(None, true), "owly=debug,owlyd=debug,info");
        assert_eq!(resolved_rust_log(None, false), "owly=info,owlyd=info,warn");
    }

    #[test]
    fn creates_private_log_file_and_rotates_when_oversized() {
        let root = temp_dir("rotate");
        let log_path = root.join("daemon.log");
        fs::write(&log_path, vec![b'x'; 128]).unwrap();

        rotate_if_oversized(&log_path, 64).unwrap();
        assert!(!log_path.exists());
        let backup = root.join("daemon.log.1");
        assert!(backup.exists());

        let (_out, _err, created) = open_daemon_stdio(&root, "owly=debug,info").unwrap();
        assert_eq!(created, log_path);
        #[cfg(unix)]
        {
            let mode = fs::metadata(&created).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }
        let body = fs::read_to_string(&created).unwrap();
        assert!(body.contains("starting desktop-managed daemon"));

        let _ = fs::remove_dir_all(root);
    }
}
