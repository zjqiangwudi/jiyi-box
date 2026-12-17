use std::{
    ffi::{CStr, CString, c_char},
    path::PathBuf,
    sync::{Mutex, OnceLock},
};

use jiyi_box_core::{RunningEngine, config::EngineConfig, start_engine};
use tokio::runtime::Runtime;

struct FfiState {
    runtime: Runtime,
    running: RunningEngine,
}

static ENGINE_STATE: OnceLock<Mutex<Option<FfiState>>> = OnceLock::new();
static LAST_ERROR: OnceLock<Mutex<Option<String>>> = OnceLock::new();

fn state_lock() -> &'static Mutex<Option<FfiState>> {
    ENGINE_STATE.get_or_init(|| Mutex::new(None))
}

fn error_lock() -> &'static Mutex<Option<String>> {
    LAST_ERROR.get_or_init(|| Mutex::new(None))
}

fn set_last_error(msg: impl Into<String>) {
    if let Ok(mut guard) = error_lock().lock() {
        *guard = Some(msg.into());
    }
}

fn clear_last_error() {
    if let Ok(mut guard) = error_lock().lock() {
        *guard = None;
    }
}

/// Start the embedded Rust BitTorrent + HTTP loopback engine.
/// Returns the bound localhost port (> 0) on success, or -1 on error (inspect `jiyi_last_error`).
#[unsafe(no_mangle)]
pub extern "C" fn jiyi_engine_start(
    download_dir: *const c_char,
    persistence_dir: *const c_char,
) -> i32 {
    let result = std::panic::catch_unwind(|| -> Result<i32, String> {
        clear_last_error();

        let mut guard = state_lock()
            .lock()
            .map_err(|_| "引擎状态锁损坏".to_string())?;
        if let Some(existing) = guard.as_ref() {
            return Ok(existing.running.port as i32);
        }

        let download_str = unsafe { read_c_str(download_dir, "download_dir")? };
        let persist_str = unsafe { read_c_str(persistence_dir, "persistence_dir")? };

        let runtime = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .thread_name("jiyi-box-rt")
            .build()
            .map_err(|e| format!("创建 Tokio 运行时失败: {e}"))?;

        let cfg = EngineConfig::local(PathBuf::from(download_str), PathBuf::from(persist_str));
        let running = runtime
            .block_on(start_engine(cfg))
            .map_err(|e| format!("{e:#}"))?;
        let port = running.port as i32;

        *guard = Some(FfiState { runtime, running });
        Ok(port)
    });

    match result {
        Ok(Ok(port)) => port,
        Ok(Err(msg)) => {
            set_last_error(msg);
            -1
        }
        Err(_) => {
            set_last_error("Rust 引擎启动时发生未知 Panic");
            -2
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn jiyi_engine_port() -> i32 {
    state_lock()
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|s| s.running.port as i32))
        .unwrap_or(0)
}

#[unsafe(no_mangle)]
pub extern "C" fn jiyi_engine_stop() {
    let _ = std::panic::catch_unwind(|| {
        if let Ok(mut guard) = state_lock().lock()
            && let Some(state) = guard.take()
        {
            state.runtime.block_on(state.running.shutdown());
            drop(state.runtime);
        }
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn jiyi_last_error() -> *mut c_char {
    let msg = error_lock()
        .lock()
        .ok()
        .and_then(|mut g| g.take());
    match msg {
        Some(text) => CString::new(text)
            .map(|c| c.into_raw())
            .unwrap_or(std::ptr::null_mut()),
        None => std::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn jiyi_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

unsafe fn read_c_str(ptr: *const c_char, name: &str) -> Result<String, String> {
    if ptr.is_null() {
        return Err(format!("参数 {name} 不能为空指针"));
    }
    let c_str = unsafe { CStr::from_ptr(ptr) };
    c_str
        .to_str()
        .map(|s| s.to_string())
        .map_err(|e| format!("参数 {name} UTF-8 解码失败: {e}"))
}

/// Android JNI entry point called from `MainActivity.onCreate` to initialize
/// `rustls-platform-verifier` with the Android `Context` and `ClassLoader`,
/// enabling HTTPS trackers and HTTPS public torrent caches (`itorrents.org`) without panicking.
#[cfg(target_os = "android")]
#[unsafe(no_mangle)]
pub extern "system" fn Java_io_jiyibox_jiyi_1box_MainActivity_nativeInitAndroidTls<'local>(
    mut unowned_env: jni::EnvUnowned<'local>,
    _class: jni::objects::JClass<'local>,
    context: jni::objects::JObject<'local>,
) -> jni::sys::jint {
    let outcome = unowned_env.with_env(|env| -> Result<jni::sys::jint, jni::errors::Error> {
        rustls_platform_verifier::android::init_with_env(env, context)?;
        Ok(1)
    });
    outcome.resolve::<jni::errors::ThrowRuntimeExAndDefault>()
}
