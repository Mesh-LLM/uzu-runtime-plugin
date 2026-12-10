#[cfg(unix)]
use anyhow::Context;
use anyhow::Result;
use std::{
    path::Path,
    process::{ExitStatus, Stdio},
};
use tokio::process::{Child, Command};

#[cfg(windows)]
use std::os::windows::io::OwnedHandle;

#[cfg(windows)]
mod windows;
#[cfg(windows)]
pub use windows::{run_supervisor, supervisor_arguments};

pub struct Engine {
    child: Child,
    #[cfg(windows)]
    job: OwnedHandle,
}

impl Engine {
    pub async fn start(executable: &Path, model: &str, port: u16) -> Result<Self> {
        let port = port.to_string();
        let arguments = [
            "server",
            "--model",
            model,
            "--host",
            "127.0.0.1",
            "--port",
            &port,
            "--no-prefix-cache",
        ];
        #[cfg(unix)]
        {
            // The supervisor reaps its own child even if Mesh kills this plugin.
            // Engine arguments remain separate argv items.
            let supervisor = r#"parent=$1; shift
"$@" & child=$!
cleanup() { trap - TERM INT EXIT; kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; }
trap 'cleanup; exit' TERM INT
trap cleanup EXIT
while kill -0 "$parent" 2>/dev/null && kill -0 "$child" 2>/dev/null; do sleep 1; done
kill "$child" 2>/dev/null
wait "$child"
"#;
            let child = Command::new("/bin/sh")
                .args([
                    "-c",
                    supervisor,
                    "uzu-supervisor",
                    &std::process::id().to_string(),
                ])
                .arg(executable)
                .args(arguments)
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::inherit())
                .spawn()
                .context("start Uzu supervisor")?;
            Ok(Self { child })
        }
        #[cfg(windows)]
        {
            windows::start(executable, arguments).await
        }
    }

    pub async fn wait(&mut self) -> std::io::Result<ExitStatus> {
        self.child.wait().await
    }

    pub async fn stop(mut self) {
        #[cfg(unix)]
        if let Some(id) = self.child.id() {
            let _ = Command::new("/bin/kill")
                .args(["-TERM", &id.to_string()])
                .status()
                .await;
        }
        #[cfg(windows)]
        drop(self.job);

        let _ = self.child.wait().await;
    }
}
