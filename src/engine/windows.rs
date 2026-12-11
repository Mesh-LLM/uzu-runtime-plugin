use super::{Command, Engine, Stdio};
use anyhow::{Context, Result, bail};
use std::{
    ffi::{OsStr, OsString},
    io::{self, Read},
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    path::Path,
    ptr,
};
use tokio::io::AsyncWriteExt;
use windows_sys::Win32::System::JobObjects::{
    AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation,
    SetInformationJobObject,
};

const SUPERVISOR: &str = "--supervise-engine";
const START: [u8; 1] = [1];

pub(super) async fn start(executable: &Path, arguments: [&str; 8]) -> Result<Engine> {
    let job = create_job().context("create Uzu process job")?;
    let mut child = Command::new(std::env::current_exe()?)
        .arg(SUPERVISOR)
        .arg(executable)
        .args(arguments)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .kill_on_drop(true)
        .spawn()
        .context("start Uzu supervisor")?;
    let process = child.raw_handle().context("Uzu supervisor has exited")?;
    // SAFETY: both handles are owned and remain open for this call.
    if unsafe { AssignProcessToJobObject(job.as_raw_handle(), process) } == 0 {
        return Err(io::Error::last_os_error()).context("assign Uzu supervisor to its job");
    }
    // The supervisor cannot start the engine before assignment. Descendants
    // inherit the job, and Windows closes the plugin's job handle on exit.
    child
        .stdin
        .take()
        .context("open Uzu supervisor control pipe")?
        .write_all(&START)
        .await
        .context("authorize Uzu supervisor to launch")?;
    Ok(Engine { child, job })
}

fn create_job() -> io::Result<OwnedHandle> {
    // SAFETY: null attributes create a non-inheritable handle to an unnamed job.
    let raw = unsafe { CreateJobObjectW(ptr::null(), ptr::null()) };
    if raw.is_null() {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: the successful call returned an owned handle.
    let job = unsafe { OwnedHandle::from_raw_handle(raw) };
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    // SAFETY: the buffer matches the requested information class and lives
    // until the synchronous call returns.
    if unsafe {
        SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            ptr::from_ref(&limits).cast(),
            size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        )
    } == 0
    {
        return Err(io::Error::last_os_error());
    }
    Ok(job)
}

pub fn supervisor_arguments() -> Option<impl Iterator<Item = OsString>> {
    let mut arguments = std::env::args_os().skip(1);
    (arguments.next().as_deref() == Some(OsStr::new(SUPERVISOR))).then_some(arguments)
}

pub async fn run_supervisor(mut arguments: impl Iterator<Item = OsString>) -> Result<()> {
    let mut start = [0];
    io::stdin()
        .read_exact(&mut start)
        .context("read Uzu supervisor launch signal")?;
    if start != START {
        bail!("invalid Uzu supervisor launch signal");
    }
    let executable = arguments.next().context("missing Uzu engine path")?;
    let status = Command::new(executable)
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .status()
        .await
        .context("run Uzu engine")?;
    if !status.success() {
        bail!("Uzu engine exited: {status}");
    }
    Ok(())
}
