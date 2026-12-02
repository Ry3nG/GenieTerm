// Copyright 2026, GenieTerm. Apache-2.0.

use anyhow::{anyhow, ensure, Context, Result};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine as _,
};
use ring::{
    rand::{SecureRandom, SystemRandom},
    signature::{Ed25519KeyPair, KeyPair},
};
use serde_json::json;
use std::{
    fs,
    io::{BufRead, BufReader, Write},
    os::{fd::OwnedFd, unix::net::UnixStream},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    time::{SystemTime, UNIX_EPOCH},
};
use tempfile::TempDir;
use uuid::Uuid;

use super::TIMEOUT;

pub(super) struct Helper {
    child: Child,
    socket: PathBuf,
    shell: Option<i32>,
    _profile: TempDir,
}

impl Drop for Helper {
    fn drop(&mut self) {
        #[cfg(target_os = "macos")]
        self.stop_shell();
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = fs::remove_file(&self.socket);
    }
}

pub(super) struct Identity {
    pub job: Uuid,
    pub client: Uuid,
    pub stream: Uuid,
    pub proof: String,
    pub jwt: String,
    public_key: String,
}

impl Identity {
    pub fn new() -> Result<Self> {
        let random = SystemRandom::new();
        let mut seed = [0; 32];
        let mut proof = [0; 32];
        random
            .fill(&mut seed)
            .map_err(|_| anyhow!("OS random source unavailable"))?;
        random
            .fill(&mut proof)
            .map_err(|_| anyhow!("OS random source unavailable"))?;
        let key = Ed25519KeyPair::from_seed_unchecked(&seed)
            .map_err(|_| anyhow!("Ed25519 key initialization failed"))?;
        let job = Uuid::new_v4();
        let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
        let header = URL_SAFE_NO_PAD.encode(br#"{"alg":"EdDSA","typ":"JWT"}"#);
        let claims = json!({"iss":"waveterm","iat":now,"exp":now+60,"mainserver":true,"jobid":job.to_string()});
        let body = format!(
            "{header}.{}",
            URL_SAFE_NO_PAD.encode(serde_json::to_vec(&claims)?)
        );
        let signature = URL_SAFE_NO_PAD.encode(key.sign(body.as_bytes()).as_ref());
        Ok(Self {
            job,
            client: Uuid::new_v4(),
            stream: Uuid::new_v4(),
            proof: STANDARD.encode(proof),
            jwt: format!("{body}.{signature}"),
            public_key: STANDARD.encode(key.public_key().as_ref()),
        })
    }
}

impl Helper {
    pub fn set_shell(&mut self, pid: i64) -> Result<()> {
        let pid = i32::try_from(pid)?;
        ensure!(pid > 1, "invalid job shell PID");
        self.shell = Some(pid);
        Ok(())
    }

    #[cfg(target_os = "macos")]
    fn stop_shell(&self) {
        let helper = self.child.id();
        if let Some(pid) = self.shell {
            stop_owned_child(helper, pid);
        } else {
            // A failed startjob handshake may leave a shell running before its PID arrives.
            // Stop the helper before enumerating, so it cannot fork after our last check.
            if unsafe { libc::kill(helper as i32, libc::SIGSTOP) } != 0 {
                return;
            }
            let mut status = std::mem::MaybeUninit::<libc::siginfo_t>::uninit();
            loop {
                let result = unsafe {
                    libc::waitid(
                        libc::P_PID,
                        helper,
                        status.as_mut_ptr(),
                        libc::WSTOPPED | libc::WEXITED | libc::WNOWAIT,
                    )
                };
                if result == 0
                    || std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted
                {
                    break;
                }
            }
            for pid in list_pids(helper as i32, libc::proc_listchildpids) {
                stop_owned_child(helper, pid);
            }
        }
    }

    pub fn launch(binary: &Path, profile: TempDir, ids: &Identity) -> Result<(Self, UnixStream)> {
        let uid = unsafe { libc::getuid() };
        let socket = PathBuf::from(format!("/tmp/genieterm-{uid}/{}.sock", ids.job));
        let (ready, signal) = UnixStream::pair()?;
        ready.set_read_timeout(Some(TIMEOUT))?;
        // The existing helper requires an inherited readiness fd 3. The shell only duplicates
        // the descriptor; the executable and its arguments are passed positionally.
        let child = Command::new("/bin/sh")
            .args(["-c", "exec 3>&1; exec \"$@\"", "genieterm-native"])
            .arg(binary)
            .arg("jobmanager")
            .arg("--jobid")
            .arg(ids.job.to_string())
            .arg("--clientid")
            .arg(ids.client.to_string())
            .env_clear()
            .env("HOME", profile.path())
            .env("PATH", "/usr/bin:/bin")
            .env("WAVETERM_PUBLICKEY", &ids.public_key)
            .stdin(Stdio::piped())
            .stdout(Stdio::from(OwnedFd::from(signal)))
            .stderr(Stdio::null())
            .spawn()
            .context("launch packaged GenieTerm job manager")?;
        let mut process = Self {
            child,
            socket,
            shell: None,
            _profile: profile,
        };
        writeln!(
            process
                .child
                .stdin
                .take()
                .context("missing helper startup pipe")?,
            "Wave-JobAccessToken:{}",
            ids.proof
        )?;
        let mut status = String::new();
        BufReader::new(ready)
            .read_line(&mut status)
            .context("wait for helper readiness")?;
        ensure!(
            status.trim() == "Wave-JobManagerStart",
            "job manager failed before reporting ready"
        );
        let conn = UnixStream::connect(&process.socket).context("connect to job manager")?;
        conn.set_read_timeout(Some(TIMEOUT))?;
        conn.set_write_timeout(Some(TIMEOUT))?;
        Ok((process, conn))
    }
}

#[cfg(target_os = "macos")]
fn list_pids(id: i32, list: unsafe extern "C" fn(i32, *mut libc::c_void, i32) -> i32) -> Vec<i32> {
    let mut pids = vec![0i32; 16];
    loop {
        // libproc accepts a size in bytes and returns a count in process IDs.
        let size = std::mem::size_of_val(pids.as_slice()) as i32;
        let count = unsafe { list(id, pids.as_mut_ptr().cast(), size) }.max(0) as usize;
        if count < pids.len() {
            pids.truncate(count);
            return pids;
        }
        pids.resize(pids.len() * 2, 0);
    }
}

#[cfg(target_os = "macos")]
fn child_info(helper: u32, pid: i32) -> Option<libc::proc_bsdinfo> {
    let mut info = std::mem::MaybeUninit::<libc::proc_bsdinfo>::uninit();
    let size = std::mem::size_of::<libc::proc_bsdinfo>() as i32;
    let read = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTBSDINFO,
            0,
            info.as_mut_ptr().cast(),
            size,
        )
    };
    if read != size {
        return None;
    }
    let info = unsafe { info.assume_init() };
    (info.pbi_ppid == helper).then_some(info)
}

#[cfg(target_os = "macos")]
fn stop_owned_child(helper: u32, pid: i32) {
    let Some(shell) = child_info(helper, pid) else {
        return;
    };
    let foreground = shell.e_tpgid as i32;
    // A foreground pipeline can outlive its group leader. Validate the PTY session
    // using a current member, including when the foreground group is the shell's.
    let owns_group = || {
        foreground > 1
            && list_pids(foreground, libc::proc_listpgrppids)
                .iter()
                .any(|&member| unsafe {
                    libc::getpgid(member) == foreground && libc::getsid(member) == pid
                })
    };
    let signal = |sig| {
        let grouped = owns_group() && unsafe { libc::kill(-foreground, sig) } == 0;
        if (!grouped || foreground != pid) && child_info(helper, pid).is_some() {
            unsafe { libc::kill(pid, sig) };
        }
    };
    signal(libc::SIGHUP);
    for _ in 0..12 {
        if child_info(helper, pid).is_none() && !owns_group() {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    signal(libc::SIGKILL);
}
