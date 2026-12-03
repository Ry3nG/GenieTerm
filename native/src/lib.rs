// Copyright 2026, GenieTerm. Apache-2.0.

mod backend;
mod engine;
mod table;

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
    fn new(cols: u16, rows: u16, wake: WakeFn, context: *mut c_void) -> Self {
        Self {
            screen: Mutex::new(Screen {
                engine: Engine::new(cols, rows),
                exit: None,
            }),
            pending: AtomicBool::new(false),
            wake,
            context: context as usize,
        }
    }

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
    local: Option<Local>,
}

struct Local {
    interrupt: UnixStream,
    input: mpsc::Sender<Write>,
    writer: Option<thread::JoinHandle<()>>,
}

impl Drop for Local {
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
        let session = Arc::new(Session::new(cols, rows, wake, context));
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
            local: Some(Local {
                interrupt,
                input,
                writer: Some(writer),
            }),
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
extern "C" fn gt_open_external(
    cols: u16,
    rows: u16,
    wake: Option<WakeFn>,
    context: *mut c_void,
) -> *mut Window {
    let Some(wake) = wake else {
        set_error("Missing window callback");
        return ptr::null_mut();
    };
    let (cols, rows) = dimensions(cols, rows);
    Box::into_raw(Box::new(Window {
        session: Arc::new(Session::new(cols, rows, wake, context)),
        local: None,
    }))
}

type ReplyFn = extern "C" fn(*mut c_void, *const u8, usize);

// A null reply handler suppresses terminal replies during file replay.
#[no_mangle]
unsafe extern "C" fn gt_feed(
    window: *mut Window,
    bytes: *const u8,
    length: usize,
    epoch: u64,
    offset: u64,
    reply_fn: Option<ReplyFn>,
    context: *mut c_void,
) -> i64 {
    let Some(window) = window.as_ref() else {
        return -1;
    };
    let bytes = if bytes.is_null() {
        &[]
    } else {
        std::slice::from_raw_parts(bytes, length)
    };
    let (reply, deadline) = {
        let mut screen = window.session.screen.lock().unwrap();
        screen.engine.set_position(epoch, offset);
        let reply = screen.engine.feed(bytes);
        (reply, screen.engine.sync_deadline())
    };
    if let Some(callback) = reply_fn.filter(|_| !reply.is_empty()) {
        callback(context, reply.as_ptr(), reply.len());
    }
    window.session.notify();
    deadline.map_or(-1, |deadline| {
        deadline
            .saturating_duration_since(Instant::now())
            .as_millis() as i64
            + 1
    })
}

#[no_mangle]
unsafe extern "C" fn gt_reset(window: *mut Window, cols: u16, rows: u16) {
    if let Some(window) = window.as_ref() {
        let (cols, rows) = dimensions(cols, rows);
        window
            .session
            .screen
            .lock()
            .unwrap()
            .engine
            .reset(cols, rows);
        window.session.notify();
    }
}

#[no_mangle]
unsafe extern "C" fn gt_configure(window: *mut Window, history: u32, colors: *const [u32; 18]) {
    if let (Some(window), Some(colors)) = (window.as_ref(), colors.as_ref()) {
        window
            .session
            .screen
            .lock()
            .unwrap()
            .engine
            .configure(history.min(100_000) as usize, *colors);
        window.session.notify();
    }
}

#[no_mangle]
unsafe extern "C" fn gt_effects(window: *mut Window, bell: *mut u8) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return std::ptr::null_mut();
    };
    let mut screen = window.session.screen.lock().unwrap();
    if let Some(out) = bell.as_mut() {
        *out = std::mem::take(&mut screen.engine.bell) as u8;
    }
    screen
        .engine
        .clipboard
        .take()
        .and_then(|s| CString::new(s).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
unsafe extern "C" fn gt_link(window: *mut Window, row: i32, col: u16) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return ptr::null_mut();
    };
    window
        .session
        .screen
        .lock()
        .unwrap()
        .engine
        .hyperlink(row, col)
        .and_then(|s| CString::new(s).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}

#[no_mangle]
unsafe extern "C" fn gt_status(window: *mut Window, status: *const c_char) {
    if let Some(window) = window.as_ref() {
        window.session.screen.lock().unwrap().exit =
            (!status.is_null()).then(|| CStr::from_ptr(status).to_string_lossy().into_owned());
        window.session.notify();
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
    if let Some(local) = window.as_ref().and_then(|w| w.local.as_ref()) {
        if !bytes.is_null() && length > 0 {
            let _ = local.input.send(Write::Bytes(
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
        if let Some(local) = &window.local {
            let _ = local.input.send(Write::Size(cols, rows));
        }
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
unsafe extern "C" fn gt_clear_scrollback(window: *mut Window) {
    if let Some(window) = window.as_ref() {
        window
            .session
            .screen
            .lock()
            .unwrap()
            .engine
            .clear_scrollback();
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
unsafe extern "C" fn gt_text_block(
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
        .text_block(start_row, start_col, end_row, end_col);
    CString::new(text.replace('\0', ""))
        .unwrap_or_default()
        .into_raw()
}

#[no_mangle]
unsafe extern "C" fn gt_wrapped_bounds(
    window: *mut Window,
    row: i32,
    first: *mut i32,
    last: *mut i32,
) -> bool {
    let Some(window) = window.as_ref() else {
        return false;
    };
    let bounds = window
        .session
        .screen
        .lock()
        .unwrap()
        .engine
        .wrapped_bounds(row);
    if let Some(out) = first.as_mut() {
        *out = bounds[0];
    }
    if let Some(out) = last.as_mut() {
        *out = bounds[1];
    }
    true
}

#[no_mangle]
unsafe extern "C" fn gt_find(
    window: *mut Window,
    query: *const c_char,
    row: i32,
    col: i32,
    backwards: bool,
) -> *mut c_char {
    let Some(window) = window.as_ref().filter(|_| !query.is_null()) else {
        return ptr::null_mut();
    };
    let needle = CStr::from_ptr(query).to_string_lossy();
    let hit = window
        .session
        .screen
        .lock()
        .unwrap()
        .engine
        .find(&needle, row, col, backwards);
    hit.map_or(ptr::null_mut(), |cells| json_string(&cells))
}

#[no_mangle]
unsafe extern "C" fn gt_search(
    window: *mut Window,
    query: *const c_char,
    start: i32,
    end: i32,
) -> *mut c_char {
    let Some(window) = window.as_ref().filter(|_| !query.is_null()) else {
        return ptr::null_mut();
    };
    let needle = CStr::from_ptr(query).to_string_lossy();
    let rows = window
        .session
        .screen
        .lock()
        .unwrap()
        .engine
        .search(&needle, start, end);
    json_string(&rows)
}

#[no_mangle]
unsafe extern "C" fn gt_free_string(string: *mut c_char) {
    if !string.is_null() {
        drop(CString::from_raw(string));
    }
}

#[no_mangle]
unsafe extern "C" fn gt_take_commands(window: *mut Window) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return ptr::null_mut();
    };
    let commands = window.session.screen.lock().unwrap().engine.take_commands();
    if commands.is_empty() {
        return ptr::null_mut();
    }
    json_string(&commands)
}

#[no_mangle]
unsafe extern "C" fn gt_retained_commands(window: *mut Window) -> *mut c_char {
    let Some(window) = window.as_ref() else {
        return ptr::null_mut();
    };
    let commands = window
        .session
        .screen
        .lock()
        .unwrap()
        .engine
        .retained_commands();
    json_string(&commands)
}

fn json_string(value: &impl Serialize) -> *mut c_char {
    serde_json::to_vec(value)
        .ok()
        .and_then(|bytes| CString::new(bytes).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}
