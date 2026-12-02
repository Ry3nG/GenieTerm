// Copyright 2026, GenieTerm. Apache-2.0.

mod helper;
mod shell;

use anyhow::{anyhow, bail, ensure, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use helper::{Helper, Identity};
use serde_json::{json, Value};
use shell::Shell;
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::Shutdown,
    os::unix::net::UnixStream,
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::Duration,
};

const TIMEOUT: Duration = Duration::from_secs(5);
const WINDOW: usize = 2 * 1024 * 1024;
const MAX_FRAME: u64 = 256 * 1024;

pub enum Event {
    Output(Vec<u8>),
    Exit(String),
}

fn write_frame(socket: &mut UnixStream, msg: &Value) -> Result<()> {
    let mut bytes = serde_json::to_vec(msg)?;
    bytes.push(b'\n');
    socket.write_all(&bytes).context("write job-manager frame")
}

struct Frames {
    socket: BufReader<UnixStream>,
    bytes: Vec<u8>,
}

impl Frames {
    fn next(&mut self) -> Result<Value> {
        self.bytes.clear();
        let n = (&mut self.socket)
            .take(MAX_FRAME)
            .read_until(b'\n', &mut self.bytes)?;
        ensure!(n > 0, "job-manager connection closed");
        ensure!(
            self.bytes.last() == Some(&b'\n'),
            "incomplete or oversized job-manager frame"
        );
        Ok(serde_json::from_slice(&self.bytes)?)
    }

    fn authenticate(&mut self, socket: &mut UnixStream, ids: &Identity) -> Result<()> {
        write_frame(
            socket,
            &json!({"command":"authenticatetojobmanager","reqid":"auth","source":"native","data":{"jobaccesstoken":ids.jwt}}),
        )?;
        let mut verified = false;
        loop {
            let msg = self.next()?;
            if msg["resid"] == "auth" {
                rpc_result(&msg)?;
                ensure!(verified, "missing job-manager identity proof");
                return Ok(());
            }
            ensure!(
                msg["command"] == "authenticatejobmanager" && !verified,
                "unexpected job-manager handshake"
            );
            ensure!(
                msg["data"]["jobid"] == ids.job.to_string()
                    && msg["data"]["jobauthtoken"] == ids.proof,
                "job-manager identity mismatch"
            );
            let req = msg["reqid"]
                .as_str()
                .context("missing job-manager handshake request ID")?;
            write_frame(socket, &json!({"resid":req}))?;
            verified = true;
        }
    }
}

fn rpc_result(msg: &Value) -> Result<()> {
    if let Some(error) = msg["error"].as_str().filter(|s| !s.is_empty()) {
        bail!("job manager: {error}");
    }
    Ok(())
}

struct Writer {
    socket: UnixStream,
    job: String,
}

impl Writer {
    fn control(&mut self, request_id: u64, data: &Value) -> Result<()> {
        write_frame(
            &mut self.socket,
            &json!({
                "command": "jobinput", "reqid": format!("input-{request_id}"), "data": data
            }),
        )
    }
}

enum Admission {
    Queued,
    QueueFull,
}

fn input_admission(frame: &Value) -> Result<Admission> {
    // QuickReorderQueue returns this exact error before recording or applying the item.
    let capacity = frame["error"]
        .as_str()
        .and_then(|error| error.strip_prefix("queue is full, cannot accept new items, cap: "));
    if capacity.is_some_and(|cap| !cap.is_empty() && cap.bytes().all(|b| b.is_ascii_digit())) {
        return Ok(Admission::QueueFull);
    }
    rpc_result(frame)?;
    Ok(Admission::Queued)
}

struct InputOrder {
    seq: u64,
    request_id: u64,
    replies: mpsc::Receiver<(u64, Result<Admission>)>,
}

impl InputOrder {
    fn submit(&mut self, writer: &Mutex<Writer>, mut data: Value) -> Result<()> {
        self.seq += 1;
        data["seqnum"] = json!(self.seq);
        data["inputsessionid"] = json!("native");
        data["jobid"] = json!(writer.lock().unwrap().job);
        loop {
            self.request_id += 1;
            writer.lock().unwrap().control(self.request_id, &data)?;
            let (confirmed, result) = self
                .replies
                .recv_timeout(TIMEOUT)
                .context("wait for job input acknowledgement")?;
            ensure!(
                confirmed == self.request_id,
                "unexpected job input acknowledgement"
            );
            if let Admission::Queued = result? {
                return Ok(());
            }
            // A closed socket stops the reader and disconnects replies, including on window close.
            match self.replies.recv_timeout(Duration::from_millis(20)) {
                Err(mpsc::RecvTimeoutError::Timeout) => continue,
                Err(mpsc::RecvTimeoutError::Disconnected) => bail!("job input disconnected"),
                Ok(_) => bail!("unexpected job input acknowledgement"),
            }
        }
    }
}

struct Output {
    stream: String,
    next_byte: u64,
    finished: bool,
    exit: Option<String>,
}

impl Output {
    fn handle(
        &mut self,
        frame: &Value,
        writer: &Mutex<Writer>,
        on_event: &impl Fn(Event),
    ) -> Result<()> {
        rpc_result(frame)?;
        let data = &frame["data"];
        match frame["command"].as_str() {
            Some("streamdata") => {
                ensure!(
                    data["id"] == self.stream,
                    "unexpected terminal output stream"
                );
                ensure!(
                    data["seq"].as_u64() == Some(self.next_byte),
                    "out-of-order terminal output"
                );
                if let Some(encoded) = data["data64"].as_str() {
                    let bytes = STANDARD.decode(encoded)?;
                    self.next_byte += bytes.len() as u64;
                    on_event(Event::Output(bytes));
                }
                let error = data["error"].as_str().unwrap_or("");
                self.finished = data["eof"].as_bool().unwrap_or(false) || !error.is_empty();
                let mut writer = writer.lock().unwrap();
                write_frame(
                    &mut writer.socket,
                    &json!({"command":"streamdataack","data":{"id":self.stream,"seq":self.next_byte,"rwnd":WINDOW,"fin":self.finished}}),
                )?;
                if !error.is_empty() {
                    bail!("terminal output: {error}");
                }
            }
            Some("jobcmdexited") => {
                self.exit = Some(
                    match (data["exitcode"].as_i64(), data["exitsignal"].as_str()) {
                        (Some(code), _) => format!("Shell exited ({code})"),
                        (_, Some(signal)) => format!("Shell exited ({signal})"),
                        _ => "Shell exited".into(),
                    },
                );
                if let Some(req) = frame["reqid"].as_str() {
                    write_frame(&mut writer.lock().unwrap().socket, &json!({"resid":req}))?;
                }
            }
            Some(other) => {
                if let Some(req) = frame["reqid"].as_str() {
                    write_frame(
                        &mut writer.lock().unwrap().socket,
                        &json!({"resid":req,"error":format!("unsupported native terminal request {other}")}),
                    )?;
                }
            }
            None => {}
        }
        Ok(())
    }
}

pub struct Backend {
    writer: Arc<Mutex<Writer>>,
    input_order: Mutex<InputOrder>,
    interrupt: UnixStream,
    stopping: Arc<AtomicBool>,
    worker: Option<JoinHandle<()>>,
}

impl Backend {
    pub fn interrupt_handle(&self) -> Result<UnixStream> {
        Ok(self.interrupt.try_clone()?)
    }

    pub fn start(
        helper: &Path,
        cols: u16,
        rows: u16,
        on_event: impl Fn(Event) + Send + Sync + 'static,
    ) -> Result<Self> {
        Self::with_shell(helper, cols, rows, Shell::current(), on_event)
    }

    fn with_shell(
        helper: &Path,
        cols: u16,
        rows: u16,
        mut shell: Shell,
        on_event: impl Fn(Event) + Send + Sync + 'static,
    ) -> Result<Self> {
        ensure!(cols > 0 && rows > 0, "invalid terminal dimensions");
        let binary = helper.canonicalize().context("find GenieTerm helper")?;
        let profile = tempfile::Builder::new()
            .prefix("genieterm-native-")
            .tempdir()?;
        shell.integrate(profile.path(), &binary)?;
        let ids = Identity::new()?;
        let (mut process, mut conn) = Helper::launch(&binary, profile, &ids)?;
        let mut frames = Frames {
            socket: BufReader::new(conn.try_clone()?),
            bytes: Vec::new(),
        };
        frames.authenticate(&mut conn, &ids)?;
        let stream = ids.stream.to_string();
        let job = ids.job.to_string();
        write_frame(
            &mut conn,
            &json!({"command":"startjob","reqid":"start","source":"native","data":{
            "cmd":shell.path,"args":shell.args,"env":shell.env,"termsize":{"cols":cols,"rows":rows},
            "streammeta":{"id":stream,"rwnd":WINDOW,"readerrouteid":"native","writerrouteid":format!("job:{job}")}}}),
        )?;
        let interrupt = conn.try_clone()?;
        let writer = Arc::new(Mutex::new(Writer { socket: conn, job }));
        let mut output = Output {
            stream,
            next_byte: 0,
            finished: false,
            exit: None,
        };
        loop {
            let frame = frames.next()?;
            if frame["resid"] == "start" {
                rpc_result(&frame)?;
                process.set_shell(
                    frame["data"]["cmdpid"]
                        .as_i64()
                        .context("job manager omitted shell PID")?,
                )?;
                break;
            }
            output.handle(&frame, &writer, &on_event)?;
        }
        frames.socket.get_ref().set_read_timeout(None)?;
        let stopping = Arc::new(AtomicBool::new(false));
        let closing = stopping.clone();
        let send = writer.clone();
        let (acknowledge, replies) = mpsc::channel();
        let worker = thread::Builder::new()
            .name("genieterm-pty".into())
            .spawn(move || {
                let result = (|| -> Result<String> {
                    loop {
                        if output.finished && output.exit.is_some() {
                            return Ok(output.exit.take().unwrap());
                        }
                        let frame = frames.next()?;
                        if let Some(request) = frame["resid"]
                            .as_str()
                            .and_then(|id| id.strip_prefix("input-"))
                        {
                            let _ = acknowledge.send((request.parse()?, input_admission(&frame)));
                            continue;
                        }
                        output.handle(&frame, &send, &on_event)?;
                    }
                })();
                drop(process);
                if !closing.load(Ordering::Acquire) {
                    on_event(Event::Exit(result.unwrap_or_else(|err| err.to_string())));
                }
            })?;
        Ok(Self {
            writer,
            input_order: Mutex::new(InputOrder {
                seq: 0,
                request_id: 0,
                replies,
            }),
            interrupt,
            stopping,
            worker: Some(worker),
        })
    }

    fn control(&self, data: Value) -> Result<()> {
        self.input_order
            .lock()
            .map_err(|_| anyhow!("terminal input unavailable"))?
            .submit(&self.writer, data)
    }

    pub fn input(&self, bytes: &[u8]) -> Result<()> {
        for chunk in bytes.chunks(64 * 1024) {
            self.control(json!({"inputdata64": STANDARD.encode(chunk)}))?;
        }
        Ok(())
    }

    pub fn resize(&self, cols: u16, rows: u16) -> Result<()> {
        ensure!(cols > 0 && rows > 0, "invalid terminal dimensions");
        self.control(json!({"termsize": {"cols":cols,"rows":rows}}))
    }
}

impl Drop for Backend {
    fn drop(&mut self) {
        self.stopping.store(true, Ordering::Release);
        let _ = self.interrupt.shutdown(Shutdown::Both);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod backpressure_tests;
