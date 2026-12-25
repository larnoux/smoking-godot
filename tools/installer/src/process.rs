#[cfg(target_os = "linux")]
mod linux;
mod logs;
#[cfg(windows)]
mod windows;
pub mod winfs;

use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

pub use logs::{TextWatcher, tail_text};
#[cfg(windows)]
pub use windows::{Job, enter_kill_on_close_job};

pub type Environment = BTreeMap<OsString, OsString>;

pub trait Cancellation {
    fn is_cancelled(&self) -> bool;
}

#[derive(Clone, Debug, Default)]
pub struct CancelToken {
    cancelled: Arc<AtomicBool>,
}

impl CancelToken {
    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    #[must_use]
    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }
}

impl Cancellation for CancelToken {
    fn is_cancelled(&self) -> bool {
        self.is_cancelled()
    }
}

#[derive(Clone, Copy, Debug)]
pub struct StopOn<'watch> {
    pub needle: &'watch str,
    pub paths: &'watch [PathBuf],
    pub interval: Duration,
}

impl<'watch> StopOn<'watch> {
    #[must_use]
    pub fn new(needle: &'watch str, paths: &'watch [PathBuf]) -> Self {
        Self {
            needle,
            paths,
            interval: Duration::from_millis(250),
        }
    }

    #[cfg(any(windows, target_os = "linux"))]
    fn active(&self) -> bool {
        !self.needle.is_empty() && !self.paths.is_empty()
    }
}

pub struct ChildOptions<'run> {
    pub cwd: &'run Path,
    pub timeout: Duration,
    pub env: Option<&'run Environment>,
    pub stdout_path: Option<&'run Path>,
    pub stderr_path: Option<&'run Path>,
    pub cancel: Option<&'run dyn Cancellation>,
    pub poll_interval: Duration,
    pub stop_on: Option<StopOn<'run>>,
    #[cfg(windows)]
    pub job: Option<&'run Job>,
}

impl<'run> ChildOptions<'run> {
    #[must_use]
    pub fn new(cwd: &'run Path, timeout: Duration) -> Self {
        Self {
            cwd,
            timeout,
            env: None,
            stdout_path: None,
            stderr_path: None,
            cancel: None,
            poll_interval: Duration::from_millis(50),
            stop_on: None,
            #[cfg(windows)]
            job: None,
        }
    }

    fn cancelled(&self) -> bool {
        self.cancel.is_some_and(Cancellation::is_cancelled)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ChildResult {
    pub returncode: Option<u32>,
    pub seconds: f64,
    pub timed_out: bool,
    pub stdout_path: Option<PathBuf>,
    pub stderr_path: Option<PathBuf>,
    pub cancelled: bool,
    pub stopped: String,
}

impl ChildResult {
    fn new(options: &ChildOptions<'_>) -> Self {
        Self {
            returncode: None,
            seconds: 0.0,
            timed_out: false,
            stdout_path: options.stdout_path.map(Path::to_path_buf),
            stderr_path: options.stderr_path.map(Path::to_path_buf),
            cancelled: false,
            stopped: String::new(),
        }
    }
}

#[must_use]
pub fn child_environment(extra: Option<&Environment>) -> Environment {
    filtered_environment(std::env::vars_os(), extra)
}

fn filtered_environment(
    inherited: impl IntoIterator<Item = (OsString, OsString)>,
    extra: Option<&Environment>,
) -> Environment {
    let mut env: Environment = inherited
        .into_iter()
        .filter(|(key, _)| {
            !key.as_encoded_bytes()
                .get(..6)
                .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"PYTHON"))
        })
        .collect();
    if let Some(extra) = extra {
        for (key, value) in extra {
            #[cfg(windows)]
            env.retain(|existing, _| !existing.eq_ignore_ascii_case(key));
            env.insert(key.clone(), value.clone());
        }
    }
    env
}

pub fn run_child(
    argv: &[impl AsRef<OsStr>],
    options: &ChildOptions<'_>,
) -> io::Result<ChildResult> {
    let mut result = ChildResult::new(options);
    if options.cancelled() {
        result.cancelled = true;
        return Ok(result);
    }
    let (program, arguments) = argv.split_first().ok_or_else(|| {
        io::Error::new(io::ErrorKind::InvalidInput, "child requires an executable")
    })?;
    #[cfg(windows)]
    {
        windows::run(program.as_ref(), arguments, options, result)
    }
    #[cfg(target_os = "linux")]
    {
        linux::run(program.as_ref(), arguments, options, result)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = (program, arguments);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "installer child jobs require Windows",
        ))
    }
}

#[cfg(any(windows, target_os = "linux", test))]
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum PollAction {
    Pending,
    Cancel,
    Timeout,
    ReadLogs,
}

#[cfg(any(windows, target_os = "linux", test))]
struct PollSchedule {
    timeout: Duration,
    poll_interval: Duration,
    watch_interval: Option<Duration>,
    next_watch: Duration,
}

#[cfg(any(windows, target_os = "linux", test))]
impl PollSchedule {
    fn new(timeout: Duration, poll_interval: Duration, watch_interval: Option<Duration>) -> Self {
        Self {
            timeout,
            poll_interval: poll_interval.max(Duration::from_millis(1)),
            watch_interval,
            next_watch: watch_interval.unwrap_or_default(),
        }
    }

    fn delay(&self, elapsed: Duration) -> Duration {
        self.poll_interval.min(self.timeout.saturating_sub(elapsed))
    }

    fn action(&mut self, elapsed: Duration, cancelled: bool) -> PollAction {
        if cancelled {
            return PollAction::Cancel;
        }
        if elapsed >= self.timeout {
            return PollAction::Timeout;
        }
        if let Some(interval) = self.watch_interval
            && elapsed >= self.next_watch
        {
            self.next_watch = elapsed.saturating_add(interval);
            return PollAction::ReadLogs;
        }
        PollAction::Pending
    }
}

#[cfg(test)]
mod tests {
    use super::{Environment, PollAction, PollSchedule, filtered_environment};
    use std::time::Duration;

    #[test]
    fn default_environment_removes_all_inherited_python_setting_names() {
        let inherited = [
            ("Path".into(), "tools".into()),
            ("PYTHONHOME".into(), "elsewhere".into()),
            ("pythonNewMode".into(), "yes".into()),
        ];
        let overlay = Environment::from([("PYTHONUTF8".into(), "1".into())]);
        assert_eq!(
            filtered_environment(inherited, Some(&overlay)),
            Environment::from([
                ("Path".into(), "tools".into()),
                ("PYTHONUTF8".into(), "1".into())
            ])
        );
    }

    #[test]
    fn cancel_then_timeout_then_watch_are_the_poll_priorities() {
        let mut schedule = PollSchedule::new(
            Duration::from_millis(300),
            Duration::from_millis(50),
            Some(Duration::from_millis(100)),
        );
        assert_eq!(
            schedule.action(Duration::from_millis(99), false),
            PollAction::Pending
        );
        assert_eq!(
            schedule.action(Duration::from_millis(105), false),
            PollAction::ReadLogs
        );
        assert_eq!(
            schedule.action(Duration::from_millis(200), false),
            PollAction::Pending
        );
        assert_eq!(
            schedule.action(Duration::from_millis(208), false),
            PollAction::ReadLogs
        );
        assert_eq!(
            schedule.delay(Duration::from_millis(285)),
            Duration::from_millis(15)
        );
        assert_eq!(
            schedule.action(Duration::from_millis(400), true),
            PollAction::Cancel
        );
        assert_eq!(
            schedule.action(Duration::from_millis(400), false),
            PollAction::Timeout
        );
    }
}
