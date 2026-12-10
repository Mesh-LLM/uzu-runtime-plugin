use std::{env, fs, process, thread, time::Duration};

fn main() {
    match env::args().nth(1).as_deref() {
        Some("server") => {
            let _ = process::Command::new(env::current_exe().unwrap())
                .arg("child")
                .status()
                .unwrap();
        }
        Some("child") => {
            fs::write("pid", process::id().to_string()).unwrap();
            thread::sleep(Duration::from_secs(60));
        }
        Some("unrelated") => thread::sleep(Duration::from_secs(60)),
        _ => panic!("unknown fixture mode"),
    }
}
