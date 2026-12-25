use std::ffi::OsStr;
use std::fs::File;
use std::io;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use rustix::io::Errno;
use rustix::process::{Pid, Signal, WaitId, WaitIdOptions, kill_process_group, waitid};

use super::{ChildOptions, ChildResult, PollAction, PollSchedule, TextWatcher, child_environment};

const REAP_LIMIT: Duration = Duration::from_secs(2);
const REAP_POLL: Duration = Duration::from_millis(5);

struct ActiveChild {
    child: Child,
    group: Pid,
    terminated: bool,
}

impl ActiveChild {
    fn exited(&self) -> io::Result<bool> {
        match waitid(
            WaitId::Pid(self.group),
            WaitIdOptions::EXITED | WaitIdOptions::NOHANG | WaitIdOptions::NOWAIT,
        ) {
            Ok(status) => Ok(status.is_some()),
            Err(Errno::INTR) => Ok(false),
            Err(error) => Err(error.into()),
        }
    }

    fn terminate(&mut self) -> io::Result<ExitStatus> {
        if !self.terminated {
            match kill_process_group(self.group, Signal::KILL) {
                Ok(()) | Err(Errno::SRCH) => {}
                Err(error) => return Err(error.into()),
            }
            self.terminated = true;
        }
        let started = Instant::now();
        while started.elapsed() < REAP_LIMIT {
            if let Some(status) = self.child.try_wait()? {
                return Ok(status);
            }
            thread::sleep(REAP_POLL);
        }
        Err(io::Error::new(
            io::ErrorKind::TimedOut,
            "child did not exit after group termination",
        ))
    }
}

impl Drop for ActiveChild {
    fn drop(&mut self) {
        if !self.terminated {
            let _ = self.terminate();
        }
    }
}

fn output(path: Option<&Path>) -> io::Result<Stdio> {
    path.map_or_else(
        || Ok(Stdio::null()),
        |path| File::create(path).map(Stdio::from),
    )
}

fn spawn(
    program: &OsStr,
    arguments: &[impl AsRef<OsStr>],
    options: &ChildOptions<'_>,
) -> io::Result<ActiveChild> {
    let mut command = Command::new(program);
    command.args(arguments).current_dir(options.cwd).env_clear();
    if let Some(env) = options.env {
        command.envs(env);
    } else {
        command.envs(child_environment(None));
    }
    let mut child = command
        .stdin(Stdio::null())
        .stdout(output(options.stdout_path)?)
        .stderr(output(options.stderr_path)?)
        .process_group(0)
        .spawn()?;
    let Some(group) = i32::try_from(child.id()).ok().and_then(Pid::from_raw) else {
        let _ = child.kill();
        let _ = child.try_wait();
        return Err(io::Error::other("invalid child process ID"));
    };
    Ok(ActiveChild {
        child,
        group,
        terminated: false,
    })
}

pub(super) fn run(
    program: &OsStr,
    arguments: &[impl AsRef<OsStr>],
    options: &ChildOptions<'_>,
    mut result: ChildResult,
) -> io::Result<ChildResult> {
    let started = Instant::now();
    let watch = options.stop_on.filter(super::StopOn::active);
    let mut watcher = watch.map(|watch| TextWatcher::new(watch.paths, watch.needle));
    let mut poll = PollSchedule::new(
        options.timeout,
        options.poll_interval,
        watch.map(|watch| watch.interval),
    );
    let mut child = spawn(program, arguments, options)?;
    while !child.exited()? {
        match poll.action(started.elapsed(), options.cancelled()) {
            PollAction::Pending => {}
            PollAction::Cancel => {
                result.cancelled = true;
                break;
            }
            PollAction::Timeout => {
                result.timed_out = true;
                break;
            }
            PollAction::ReadLogs => {
                if let Some(watch) =
                    watch.filter(|_| watcher.as_mut().is_some_and(TextWatcher::seen))
                {
                    watch.needle.clone_into(&mut result.stopped);
                    break;
                }
            }
        }
        thread::sleep(poll.delay(started.elapsed()));
    }
    let status = child.terminate()?;
    result.returncode = status.code().map(i32::cast_unsigned);
    result.seconds = started.elapsed().as_secs_f64();
    Ok(result)
}
