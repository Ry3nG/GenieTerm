// Copyright 2026, GenieTerm. Apache-2.0.

mod backend;
mod engine;

use backend::{Backend, Event};
use engine::Engine;
use serde::Serialize;
use std::cell::RefCell;
use std::ffi::{c_char, c_void, CStr, CString, OsStr};
use std::net::Shutdown;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread;
use std::time::Instant;

type WakeFn = extern "C" fn(*mut c_void);

thread_local! {
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::default());
}

struct Screen {
    engine: Engine,
    exit: Option<String>,
}

struct Session {
    screen: Mutex<Screen>,
    pending: AtomicBool,
    wake: WakeFn,
    // AppKit owns this opaque address until gt_close has joined the I/O threads.
    context: usize,
}

impl Session {
    fn notify(&self) {
        if !self.pending.swap(true, Ordering::AcqRel) {
            (self.wake)(self.context as *mut c_void);
        }
    }

    fn finish(&self, reason: String) {
        self.screen.lock().unwrap().exit.get_or_insert(reason);
        self.notify();
    }
}

enum Write {
    Bytes(Vec<u8>),
    Size(u16, u16),
    SyncDeadline,
    Stop,
}

struct Window {
    session: Arc<Session>,
    interrupt: UnixStream,
    input: mpsc::Sender<Write>,
    writer: Option<thread::JoinHandle<()>>,
}

impl Drop for Window {
    fn drop(&mut self) {
        // A blocked PTY paste must not hold the main thread during window teardown.
        let _ = self.interrupt.shutdown(Shutdown::Both);
        let _ = self.input.send(Write::Stop);
        if let Some(writer) = self.writer.take() {
            let _ = writer.join();
        }
    }
}

impl Window {
    fn open(
        helper: &Path,
        cols: u16,
        rows: u16,
        wake: WakeFn,
        context: *mut c_void,
    ) -> anyhow::Result<Self> {
        let session = Arc::new(Session {
            screen: Mutex::new(Screen {
                engine: Engine::new(cols, rows),
                exit: None,
            }),
            pending: AtomicBool::new(false),
            wake,
            context: context as usize,
        });
        let (input, rx) = mpsc::channel();
        let output = Arc::clone(&session);
        let replies = input.clone();
        let backend = Backend::start(helper, cols, rows, move |event| match event {
            Event::Output(bytes) => {
                let (reply, new_deadline) = {
                    let mut screen = output.screen.lock().unwrap();
                    let previous = screen.engine.sync_deadline();
                    let bytes = screen.engine.feed(&bytes);
                    let next = screen.engine.sync_deadline();
                    (bytes, next.is_some() && next != previous)
                };
                if !reply.is_empty() {
                    let _ = replies.send(Write::Bytes(reply));
                }
                if new_deadline {
                    let _ = replies.send(Write::SyncDeadline);
                }
                output.notify();
            }
            Event::Exit(reason) => output.finish(reason),
        })?;
        let interrupt = backend.interrupt_handle()?;
        let status = Arc::clone(&session);
        let writer = thread::Builder::new()
            .name("native-pty-input".into())
            .spawn(move || loop {
                let deadline = status.screen.lock().unwrap().engine.sync_deadline();
                let request = if let Some(deadline) = deadline {
                    match rx.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
                        Ok(request) => request,
                        Err(mpsc::RecvTimeoutError::Timeout) => {
                            let reply = status.screen.lock().unwrap().engine.feed(&[]);
                            status.notify();
                            if reply.is_empty() {
                                continue;
                            }
                            Write::Bytes(reply)
                        }
                        Err(mpsc::RecvTimeoutError::Disconnected) => break,
                    }
                } else if let Ok(request) = rx.recv() {
                    request
                } else {
                    break;
                };
                let result = match request {
                    Write::Bytes(bytes) => backend.input(&bytes),
                    Write::Size(cols, rows) => backend.resize(cols, rows),
                    Write::SyncDeadline => continue,
                    Write::Stop => break,
                };
                if let Err(error) = result {
                    status.finish(format!("Terminal I/O failed: {error}"));
                    break;
                }
            })?;
        Ok(Self {
            session,
            interrupt,
            input,
            writer: Some(writer),
        })
    }
}

fn set_error(message: impl ToString) {
    let message = CString::new(message.to_string().replace('\0', "�")).unwrap_or_default();
    LAST_ERROR.with(|error| *error.borrow_mut() = message);
}

#[no_mangle]
extern "C" fn gt_last_error() -> *const c_char {
    LAST_ERROR.with(|error| error.borrow().as_ptr())
}

fn dimensions(cols: u16, rows: u16) -> (u16, u16) {
    (cols.clamp(2, 1024), rows.clamp(1, 512))
}

#[no_mangle]
unsafe extern "C" fn gt_open(
    helper: *const c_char,
    cols: u16,
    rows: u16,
    wake: Option<WakeFn>,
    context: *mut c_void,
) -> *mut Window {
    let (Some(wake), false) = (wake, helper.is_null()) else {
        set_error("Missing helper path or window callback");
        return ptr::null_mut();
    };
    let path = Path::new(OsStr::from_bytes(CStr::from_ptr(helper).to_bytes()));
    let (cols, rows) = dimensions(cols, rows);
    match Window::open(path, cols, rows, wake, context) {
        Ok(window) => Box::into_raw(Box::new(window)),
        Err(error) => {
            set_error(format!("{error:#}"));
            ptr::null_mut()
        }
    }
}

#[no_mangle]
unsafe extern "C" fn gt_close(window: *mut Window) {
    if !window.is_null() {
        drop(Box::from_raw(window));
    }
}

#[no_mangle]
unsafe extern "C" fn gt_input(window: *mut Window, bytes: *const u8, length: usize) {
    if let Some(window) = window.as_ref() {
        if !bytes.is_null() && length > 0 {
            let _ = window.input.send(Write::Bytes(
                std::slice::from_raw_parts(bytes, length).to_vec(),
            ));
        }
    }
}

#[no_mangle]
unsafe extern "C" fn gt_resize(window: *mut Window, cols: u16, rows: u16) {
    if let Some(window) = window.as_ref() {
        let (cols, rows) = dimensions(cols, rows);
        window
            .session
            .screen
            .lock()
            .unwrap()
            .engine
            .resize(cols, rows);
        let _ = window.input.send(Write::Size(cols, rows));
        window.session.notify();
    }
}

#[no_mangle]
unsafe extern "C" fn gt_scroll(window: *mut Window, delta: i32) {
    if let Some(window) = window.as_ref() {
        window.session.screen.lock().unwrap().engine.scroll(delta);
        window.session.notify();
    }
}

#[no_mangle]
unsafe extern "C" fn gt_jump_command(window: *mut Window, direction: i32) {
    if let Some(window) = window.as_ref() {
        window
            .session
            .screen
            .lock()
            .unwrap()
            .engine
            .jump_command(direction);
        window.session.notify();
    }
}

#[derive(Serialize)]
struct WindowSnapshot<'a, T: Serialize> {
    #[serde(flatten)]
    grid: T,
    exit: &'a Option<String>,
}

#[no_mangle]
unsafe extern "C" fn gt_snapshot(window: *mut Window) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return ptr::null_mut();
    };
    // Reset before sampling so output arriving during a paint can schedule the next one.
    window.session.pending.store(false, Ordering::Release);
    let (grid, exit) = {
        let screen = window.session.screen.lock().unwrap();
        (screen.engine.snapshot(), screen.exit.clone())
    };
    let snapshot = WindowSnapshot { grid, exit: &exit };
    serde_json::to_vec(&snapshot)
        .ok()
        .and_then(|json| CString::new(json).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
unsafe extern "C" fn gt_text_range(
    window: *mut Window,
    start_col: i32,
    start_row: i32,
    end_col: i32,
    end_row: i32,
) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return ptr::null_mut();
    };
    let screen = window.session.screen.lock().unwrap();
    let text = screen
        .engine
        .text_range(start_row, start_col, end_row, end_col);
    CString::new(text.replace('\0', ""))
        .unwrap_or_default()
        .into_raw()
}

#[no_mangle]
unsafe extern "C" fn gt_free_string(string: *mut c_char) {
    if !string.is_null() {
        drop(CString::from_raw(string));
    }
}
