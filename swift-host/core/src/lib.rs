//! Adapter to the original account store and iPhone session contract.
#[allow(dead_code)]
#[path = "../../../src-tauri/src/providers.rs"]
mod providers;
#[allow(dead_code)]
#[path = "../../../src-tauri/src/storage.rs"]
mod storage;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/egress.rs"]
mod egress;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/hark_sessions.rs"]
mod hark_sessions;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/muse_sessions.rs"]
mod muse_sessions;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/secrets.rs"]
mod secrets;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/send_ledger.rs"]
mod send_ledger;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/hark_native.rs"]
mod hark_native;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/hark_send.rs"]
mod hark_send;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/muse_send.rs"]
mod muse_send;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/probe_cancel.rs"]
mod probe_cancel;
#[cfg(target_os = "ios")]
#[allow(dead_code)]
#[path = "../../../src-tauri/src/product_send.rs"]
mod product_send;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/account_services.rs"]
mod account_services;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/quota.rs"]
mod quota;
#[cfg(target_os = "ios")]
mod services;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/muse_watch.rs"]
mod muse_watch;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/task_monitor.rs"]
mod task_monitor;
#[cfg(target_os = "ios")]
mod send;
#[cfg(target_os = "ios")]
mod query;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/account_cookies.rs"]
mod account_cookies;
#[cfg(target_os = "ios")]
#[path = "../../../src-tauri/src/proxy_pool.rs"]
mod proxy_pool;
#[cfg(target_os = "ios")]
mod credentials;
mod session;
pub use session::session_command;

use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};
use std::fs;
use std::io::ErrorKind;
use std::path::Path;
use std::ptr;

pub fn read_manager(path: &Path) -> Result<Value, String> {
    manager_payload(load_store(path)?)
}

fn load_store(path: &Path) -> Result<storage::AccountsStoreFile, String> {
    match fs::read(path) {
        Ok(bytes) => {
            let raw: Value = serde_json::from_slice(&bytes).map_err(|e| e.to_string())?;
            if raw["version"].as_u64().is_some_and(|version| version > u64::from(storage::STORE_VERSION)) {
                return Err("账号资料需要较新版本的叠号。".into());
            }
            Ok(storage::parse_account_store(raw, true)?.0)
        }
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(storage::AccountsStoreFile::default()),
        Err(error) => Err(error.to_string()),
    }
}

fn manager_payload(store: storage::AccountsStoreFile) -> Result<Value, String> {
    let conflicts = storage::detect_conflicts(&store.accounts);
    let last_committed = store.last_committed.filter(|_| conflicts.is_empty());
    let selected_provider = last_committed.as_ref().map(|key| key.provider_id).unwrap_or(providers::ProviderId::Muse);
    let mut groups = store.account_groups;
    let mut accounts = Vec::with_capacity(store.accounts.len());
    for account in store.accounts {
        if let Some(group) = &account.group {
            let provider_groups = groups.entry(account.provider_id.as_str().to_owned()).or_default();
            if !provider_groups.contains(group) {
                provider_groups.push(group.clone());
            }
        }
        let mut row = serde_json::to_value(&account).map_err(|e| e.to_string())?;
        row["proxy"] = account.proxy.as_ref()
            .map(|proxy| json!({ "enabled": proxy.enabled, "poolEntryId": proxy.pool_entry_id }))
            .unwrap_or(Value::Null);
        accounts.push(row);
    }
    for names in groups.values_mut() {
        names.sort();
    }
    Ok(json!({
        "platform": "ios", "providers": providers::all_provider_infos(), "accounts": accounts, "accountGroups": groups,
        "selectedProviderId": selected_provider, "activeAccount": null, "switchingAccount": null, "warmAccounts": [],
        "lastCommitted": last_committed, "pendingCleanup": store.pending_cleanup, "conflicts": conflicts, "notice": null,
        "modalActive": false,
    }))
}

/// # Safety
/// The path must be a valid NUL-terminated string for this call.
#[no_mangle]
pub unsafe extern "C" fn diehao_manager_snapshot(path: *const c_char) -> *mut c_char {
    if path.is_null() {
        return ptr::null_mut();
    }
    let Some(snapshot) = CStr::from_ptr(path).to_str().ok()
        .and_then(|path| read_manager(Path::new(path)).ok()) else { return ptr::null_mut() };
    CString::new(snapshot.to_string()).map(CString::into_raw).unwrap_or(ptr::null_mut())
}

/// # Safety
/// The pointer must be null or an unfreed result of diehao_manager_snapshot.
#[no_mangle]
pub unsafe extern "C" fn diehao_manager_snapshot_free(bytes: *mut c_char) {
    if !bytes.is_null() {
        drop(CString::from_raw(bytes));
    }
}

/// # Safety
/// Both pointers must be valid NUL-terminated strings for this call.
#[no_mangle]
pub unsafe extern "C" fn diehao_manager_session(path: *const c_char, request: *const c_char) -> *mut c_char {
    if path.is_null() || request.is_null() {
        return ptr::null_mut();
    }
    let response = (|| {
        let path = CStr::from_ptr(path).to_str().map_err(|_| "账号资料路径无效。")?;
        let input = serde_json::from_slice(CStr::from_ptr(request).to_bytes()).map_err(|_| "会话请求无效。")?;
        session_command(Path::new(path), input)
    })();
    encode_response(response)
}

fn encode_response(response: Result<Value, String>) -> *mut c_char {
    let json = match response {
        Ok(value) => json!({ "value": value }),
        Err(error) => json!({ "error": error }),
    };
    CString::new(json.to_string()).map(CString::into_raw).unwrap_or(ptr::null_mut())
}
