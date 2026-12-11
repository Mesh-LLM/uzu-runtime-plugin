#![cfg(windows)]
use mesh_llm_plugin::{PROTOCOL_VERSION, bind_side_stream, proto, read_envelope, write_envelope};
use std::{
    io,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
    time::Duration,
};
use tokio::{process::Command, time};
use windows_sys::Win32::{
    Foundation::{WAIT_OBJECT_0, WAIT_TIMEOUT},
    System::Threading::{OpenProcess, PROCESS_SYNCHRONIZE, WaitForSingleObject},
};

#[tokio::test]
async fn host_disconnect_reaps_only_owned_backend() {
    check_cleanup(false).await;
}

#[tokio::test]
async fn host_kill_reaps_only_owned_backend() {
    check_cleanup(true).await;
}

async fn check_cleanup(hard_kill: bool) {
    let directory = tempfile::tempdir().unwrap();
    let executable = directory.path().join("fake-backend.exe");
    let rustc = std::env::var_os("RUSTC").unwrap_or_else(|| "rustc".into());
    let status = Command::new(rustc)
        .arg(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/lifecycle_engine.rs"
        ))
        .arg("-o")
        .arg(&executable)
        .status()
        .await
        .unwrap();
    assert!(status.success(), "could not compile the backend fixture");
    let unique = directory.path().file_name().unwrap().to_str().unwrap();
    let listener = bind_side_stream("uzu-runtime-test", unique).await.unwrap();
    let mut unrelated = Command::new(&executable)
        .arg("unrelated")
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut plugin = Command::new(env!("CARGO_BIN_EXE_uzu-plugin"))
        .current_dir(directory.path())
        .arg("--engine")
        .arg(&executable)
        .args(["--model", "fake"])
        .env("MESH_LLM_PLUGIN_ENDPOINT", listener.endpoint())
        .env("MESH_LLM_PLUGIN_TRANSPORT", "pipe")
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut stream = time::timeout(Duration::from_secs(10), listener.accept())
        .await
        .unwrap()
        .unwrap();
    write_envelope(
        &mut stream,
        &proto::Envelope {
            protocol_version: PROTOCOL_VERSION,
            plugin_id: "uzu-runtime-plugin".into(),
            request_id: 1,
            payload: Some(proto::envelope::Payload::InitializeRequest(
                proto::InitializeRequest {
                    host_protocol_version: PROTOCOL_VERSION,
                    host_version: "test".into(),
                    host_info_json: "{}".into(),
                    mesh_visibility: proto::MeshVisibility::Private as i32,
                },
            )),
        },
    )
    .await
    .unwrap();
    let reply = time::timeout(Duration::from_secs(10), read_envelope(&mut stream))
        .await
        .unwrap()
        .unwrap();
    assert!(matches!(
        reply.payload,
        Some(proto::envelope::Payload::InitializeResponse(_))
    ));
    let pid_file = directory.path().join("pid");
    let pid: u32 = time::timeout(Duration::from_secs(15), async {
        loop {
            if let Ok(pid) = std::fs::read_to_string(&pid_file)
                && let Ok(pid) = pid.trim().parse()
            {
                break pid;
            }
            assert!(
                plugin.try_wait().unwrap().is_none(),
                "plugin exited before its backend started"
            );
            time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .expect("backend did not start");
    // SAFETY: OpenProcess takes scalar arguments and returns an owned handle.
    let process = unsafe { OpenProcess(PROCESS_SYNCHRONIZE, 0, pid) };
    assert!(!process.is_null(), "{}", io::Error::last_os_error());
    // SAFETY: the successful call above returned a process handle we own.
    let process = unsafe { OwnedHandle::from_raw_handle(process) };
    // SAFETY: the handle remains open throughout the query.
    assert_eq!(
        unsafe { WaitForSingleObject(process.as_raw_handle(), 0) },
        WAIT_TIMEOUT
    );
    if hard_kill {
        plugin.kill().await.unwrap();
    }
    drop(stream);
    time::timeout(Duration::from_secs(10), plugin.wait())
        .await
        .unwrap()
        .unwrap();
    // SAFETY: the handle remains open throughout the wait.
    assert_eq!(
        unsafe { WaitForSingleObject(process.as_raw_handle(), 5_000) },
        WAIT_OBJECT_0,
        "owned backend survived plugin shutdown"
    );
    assert!(unrelated.try_wait().unwrap().is_none());
    unrelated.kill().await.unwrap();
}
