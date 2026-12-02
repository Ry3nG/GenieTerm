// Copyright 2026, GenieTerm. Apache-2.0.

use super::*;
use std::{fs, path::PathBuf, sync::mpsc, time::Instant};

fn helper_binary() -> PathBuf {
    std::env::var_os("GENIETERM_TEST_HELPER")
        .map(PathBuf::from)
        .expect("set GENIETERM_TEST_HELPER to the packaged genie executable")
}

fn shell(home: &Path) -> Shell {
    let mut shell = Shell::current();
    shell.path = "/bin/zsh".into();
    shell
        .env
        .insert("HOME".into(), home.to_string_lossy().into_owned());
    shell.env.remove("ZDOTDIR");
    shell.env.remove("TMUX");
    shell.env.remove("STY");
    shell
}

#[test]
#[ignore = "requires packaged GenieTerm helper; set GENIETERM_TEST_HELPER"]
fn real_job_markers_flow_control_resize_and_exit() -> Result<()> {
    let home = tempfile::tempdir()?;
    let (send, recv) = mpsc::channel();
    let backend =
        Backend::with_shell(&helper_binary(), 80, 24, shell(home.path()), move |event| {
            let _ = send.send(event);
        })?;
    let mut output = Vec::new();
    while !output.windows(9).any(|w| w == b"\x1b]16162;A") {
        match recv.recv_timeout(Duration::from_secs(6))? {
            Event::Output(chunk) => output.extend(chunk),
            Event::Exit(text) => bail!("unexpected exit: {text}"),
        }
    }
    backend.resize(101, 35)?;
    backend.input("stty size; printf '你好\\n'; /usr/bin/head -c 3145728 /dev/zero | LC_ALL=C /usr/bin/tr '\\000' '~'; printf '\\n'; false\r".as_bytes())?;
    backend.input(b"exit 23\r")?;
    let deadline = Instant::now() + Duration::from_secs(15);
    let status = loop {
        match recv.recv_timeout(deadline.saturating_duration_since(Instant::now()))? {
            Event::Output(chunk) => output.extend(chunk),
            Event::Exit(text) => break text,
        }
    };
    assert_eq!(status, "Shell exited (23)");
    assert!(output.iter().filter(|byte| **byte == b'~').count() >= 3145728);
    let text = String::from_utf8_lossy(&output);
    assert!(text.contains("35 101"));
    assert!(text.contains("你好"));
    assert!(text.contains("\x1b]16162;C;"));
    assert!(text.contains("\x1b]16162;D;{\"exitcode\":1}"));
    Ok(())
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires packaged GenieTerm helper; set GENIETERM_TEST_HELPER"]
fn closing_window_reaps_active_foreground_job() -> Result<()> {
    let home = tempfile::tempdir()?;
    let backend = Backend::with_shell(&helper_binary(), 80, 24, shell(home.path()), |_| {})?;
    backend.input(b"/bin/sh -c 'echo $$ > \"$HOME/foreground\"; exec /bin/sleep 30'\r")?;
    let pid = read_job_pid(home.path())?;
    drop(backend);
    assert_stopped(pid)
}

#[cfg(target_os = "macos")]
fn read_job_pid(home: &Path) -> Result<i32> {
    let deadline = Instant::now() + Duration::from_secs(5);
    loop {
        if let Some(pid) = fs::read_to_string(home.join("foreground"))
            .ok()
            .and_then(|s| s.trim().parse().ok())
        {
            return Ok(pid);
        }
        ensure!(
            Instant::now() < deadline,
            "foreground command did not start"
        );
        thread::sleep(Duration::from_millis(10));
    }
}

#[cfg(target_os = "macos")]
fn assert_stopped(pid: i32) -> Result<()> {
    let deadline = Instant::now() + Duration::from_secs(2);
    while unsafe { libc::kill(pid, 0) } == 0 {
        if Instant::now() >= deadline {
            unsafe { libc::kill(pid, libc::SIGKILL) };
            bail!("foreground command {pid} survived window close");
        }
        thread::sleep(Duration::from_millis(10));
    }
    Ok(())
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires packaged GenieTerm helper; set GENIETERM_TEST_HELPER"]
fn closing_window_reaps_foreground_in_shell_group() -> Result<()> {
    let home = tempfile::tempdir()?;
    let backend = Backend::with_shell(&helper_binary(), 80, 24, shell(home.path()), |_| {})?;
    backend.input(b"unsetopt MONITOR; /bin/sh -c 'trap \"\" HUP; echo $$ > \"$HOME/foreground\"; exec /bin/sleep 30'\r")?;
    let pid = read_job_pid(home.path())?;
    assert_eq!(unsafe { libc::getpgid(pid) }, unsafe { libc::getsid(pid) });
    drop(backend);
    assert_stopped(pid)
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires packaged GenieTerm helper; set GENIETERM_TEST_HELPER"]
fn closing_window_reaps_foreground_pipeline_without_leader() -> Result<()> {
    let home = tempfile::tempdir()?;
    let backend = Backend::with_shell(&helper_binary(), 80, 24, shell(home.path()), |_| {})?;
    backend.input(b"/bin/sh -c true | /bin/sh -c 'trap \"\" HUP; echo $$ > \"$HOME/foreground\"; exec /bin/sleep 30'\r")?;
    let pid = read_job_pid(home.path())?;
    let group = unsafe { libc::getpgid(pid) };
    assert!(group > 1 && group != pid);
    let deadline = Instant::now() + Duration::from_secs(2);
    while unsafe { libc::kill(group, 0) } == 0 && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(
        unsafe { libc::kill(group, 0) },
        -1,
        "pipeline group leader still exists"
    );
    drop(backend);
    assert_stopped(pid)
}

#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires packaged GenieTerm helper; set GENIETERM_TEST_HELPER"]
fn failed_start_reaps_shell_before_pid_was_recorded() -> Result<()> {
    let home = tempfile::tempdir()?;
    let ids = Identity::new()?;
    let (helper, mut socket) = Helper::launch(&helper_binary(), tempfile::tempdir()?, &ids)?;
    let mut frames = Frames {
        socket: BufReader::new(socket.try_clone()?),
        bytes: Vec::new(),
    };
    frames.authenticate(&mut socket, &ids)?;
    write_frame(
        &mut socket,
        &json!({
            "command":"startjob","reqid":"start","source":"native","data":{
                "cmd":"/bin/sh","args":["-c", "trap '' HUP; echo $$ > \"$HOME/foreground\"; exec /bin/sleep 30"],
                "env":{"HOME":home.path()}, "termsize":{"cols":80,"rows":24},
                "streammeta":{"id":ids.stream.to_string(),"rwnd":WINDOW,"readerrouteid":"native","writerrouteid":format!("job:{}",ids.job)}
            }
        }),
    )?;
    let pid = read_job_pid(home.path())?;
    // Simulate a lost startjob reply after the shell is already running.
    drop(frames);
    drop(socket);
    drop(helper);
    assert_stopped(pid)
}
