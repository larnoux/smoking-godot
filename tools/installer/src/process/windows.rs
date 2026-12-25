use std::ffi::OsStr;
use std::io;
use std::os::windows::io::AsRawHandle;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use process_wrap::std::{ChildWrapper, CommandWrap, CommandWrapper, CreationFlags, JobObject};

use super::{
    ChildOptions, ChildResult, PollAction, PollSchedule, TextWatcher, child_environment, winfs,
};

use windows::Win32::System::Threading::CREATE_NO_WINDOW;
const DIRECTORY_RELEASE_LIMIT: Duration = Duration::from_secs(2);
const DIRECTORY_RELEASE_POLL: Duration = Duration::from_millis(2);

#[derive(Clone, Debug)]
pub struct Job(Arc<win32job::Job>);

fn kill_on_close_job() -> io::Result<win32job::Job> {
    let mut limits = win32job::ExtendedLimitInfo::new();
    limits.limit_kill_on_job_close();
    win32job::Job::create_with_limit_info(&limits).map_err(io::Error::other)
}

impl Job {
    pub fn new() -> io::Result<Self> {
        kill_on_close_job().map(|job| Self(Arc::new(job)))
    }
}

pub fn enter_kill_on_close_job() -> io::Result<()> {
    let job = kill_on_close_job()?;
    job.assign_current_process().map_err(io::Error::other)?;
    let _process_lifetime_handle = job.into_handle();
    Ok(())
}

impl CommandWrapper for Job {
    fn post_spawn(
        &mut self,
        _: &mut Command,
        child: &mut Child,
        _: &CommandWrap,
    ) -> io::Result<()> {
        let handle = child.as_raw_handle().addr().cast_signed();
        if let Err(error) = self.0.assign_process(handle) {
            if child.kill().is_ok() {
                let _ = child.wait();
            }
            return Err(io::Error::other(error));
        }
        Ok(())
    }
}

struct ActiveChild {
    child: Box<dyn ChildWrapper>,
    terminated: bool,
}

impl ActiveChild {
    fn terminate(&mut self) -> io::Result<()> {
        self.child.start_kill()?;
        self.terminated = true;
        Ok(())
    }

    fn leader_status(&mut self) -> io::Result<Option<ExitStatus>> {
        self.child.inner_mut().try_wait()
    }

    fn wait_for_leader(&mut self) -> io::Result<ExitStatus> {
        self.child.inner_mut().wait()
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
        |path| winfs::create_log(path).map(Stdio::from),
    )
}

fn is_batch_program(program: &OsStr) -> bool {
    let Some(name) = Path::new(program).file_name() else {
        return false;
    };
    let name = name.as_encoded_bytes();
    let end = name
        .iter()
        .rposition(|byte| !matches!(byte, b' ' | b'.'))
        .map_or(0, |index| index + 1);
    let Some(start) = end.checked_sub(4) else {
        return false;
    };
    let suffix = &name[start..end];
    suffix.eq_ignore_ascii_case(b".bat") || suffix.eq_ignore_ascii_case(b".cmd")
}

fn spawn(
    program: &OsStr,
    arguments: &[impl AsRef<OsStr>],
    options: &ChildOptions<'_>,
) -> io::Result<ActiveChild> {
    if is_batch_program(program) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "child must be an executable",
        ));
    }
    let mut command = Command::new(program);
    command.args(arguments).current_dir(options.cwd).env_clear();
    if let Some(env) = options.env {
        command.envs(env);
    } else {
        command.envs(child_environment(None));
    }
    command
        .stdin(Stdio::null())
        .stdout(output(options.stdout_path)?)
        .stderr(output(options.stderr_path)?);

    let flags = CreationFlags(CREATE_NO_WINDOW);
    let mut command = CommandWrap::from(command);
    command.wrap(flags).wrap(JobObject);
    if let Some(job) = options.job {
        command.wrap(job.clone());
    }
    let child = command.spawn()?;
    Ok(ActiveChild {
        child,
        terminated: false,
    })
}

fn wait_for_working_directory(cwd: &Path) {
    let started = Instant::now();
    while !winfs::directory_released(cwd) && started.elapsed() < DIRECTORY_RELEASE_LIMIT {
        thread::sleep(DIRECTORY_RELEASE_POLL);
    }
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
    let mut status = child.leader_status()?;
    while status.is_none() {
        thread::sleep(poll.delay(started.elapsed()));
        status = child.leader_status()?;
        if status.is_some() {
            break;
        }
        match poll.action(started.elapsed(), options.cancelled()) {
            PollAction::Pending => continue,
            PollAction::Cancel => result.cancelled = true,
            PollAction::Timeout => result.timed_out = true,
            PollAction::ReadLogs => {
                let Some(watch) = watch.filter(|_| watcher.as_mut().is_some_and(TextWatcher::seen))
                else {
                    continue;
                };
                watch.needle.clone_into(&mut result.stopped);
            }
        }
        break;
    }
    child.terminate()?;
    let status = if let Some(status) = status {
        status
    } else {
        let status = child.wait_for_leader()?;
        wait_for_working_directory(options.cwd);
        status
    };
    result.returncode = status.code().map(i32::cast_unsigned);
    result.seconds = started.elapsed().as_secs_f64();
    Ok(result)
}
