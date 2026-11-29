use crate::{load_store, manager_payload, providers, storage};
use muse_native_client::proxy::ProxyConfig;
use providers::{classify_top_level_url, get_provider, NavigationDecision, ProviderId};
use serde_json::{json, Value};
use std::{fs, path::Path, sync::Mutex};

static STORE_WRITE: Mutex<()> = Mutex::new(());
/// Holds the same short write lock as the remaining Rust account operations.
/// The callback must not call back into Rust storage operations.
#[no_mangle]
pub extern "C" fn diehao_with_account_write_lock(
    context: *mut std::ffi::c_void,
    callback: extern "C" fn(*mut std::ffi::c_void),
) -> bool {
    let Ok(_guard) = STORE_WRITE.lock() else { return false; };
    callback(context);
    true
}

use storage::{AccountKey, AccountRecord, AccountsStoreFile, AuthState};
use url::Url;
use uuid::Uuid;

pub(crate) fn checked_account(store: &AccountsStoreFile, request: &Value) -> Result<usize, String> {
    let provider = request["providerId"].as_str().and_then(ProviderId::parse).ok_or("服务标识无效。")?;
    let uuid = request["uuid"].as_str().and_then(storage::normalize_uuid).ok_or("账号 UUID 无效。")?;
    if store.pending_cleanup.iter().any(|key| key.uuid == uuid) {
        return Err("此账号资料正在清理。".into());
    }
    store.accounts.iter().position(|account| account.uuid == uuid && account.provider_id == provider)
        .ok_or_else(|| "未找到该服务下的账号。".into())
}

pub(crate) fn session_spec(account: &AccountRecord) -> Result<Value, String> {
    let provider = get_provider(account.provider_id);
    let proxy = match account.proxy.as_ref().filter(|proxy| proxy.enabled) {
        Some(setting) => {
            let invalid = |_| "账号代理配置无效，已阻止打开会话。".to_string();
            setting.validate().map_err(invalid)?;
            let endpoint = ProxyConfig::parse_endpoint(&setting.uri)
                .map_err(|_| "账号代理端点无效，已阻止打开会话。")?;
            json!({
                "scheme": endpoint.scheme.to_string(), "host": endpoint.host, "port": endpoint.port,
                "username": setting.effective_username(), "credentialRef": setting.credential_ref, "enabled": true
            })
        }
        None => Value::Null,
    };
    Ok(json!({
        "providerId": account.provider_id, "providerName": provider.info.short_name,
        "uuid": account.uuid, "alias": account.alias, "autoAlias": account.auto_alias,
        "timezone": account.timezone, "language": account.language,
        "entryUrl": provider.info.entry_url, "allowedHosts": provider.allowed_hosts, "proxy": proxy,
    }))
}

pub(crate) fn authenticated_account<'a>(store: &'a AccountsStoreFile, request: &Value) -> Result<&'a AccountRecord, String> {
    if !storage::detect_conflicts(&store.accounts).is_empty() {
        return Err("请先处理账号 UUID 归属冲突。".into());
    }
    let account = &store.accounts[checked_account(store, request)?];
    if account.auth_state != AuthState::Authenticated {
        return Err("请先登录此账号。".into());
    }
    Ok(account)
}

pub(crate) fn account_context(account: &AccountRecord) -> String {
    let route = json!([account.provider_id, account.uuid, account.proxy, account.timezone]);
    let digest = ring::digest::digest(&ring::digest::SHA256, route.to_string().as_bytes());
    digest.as_ref().iter().map(|byte| format!("{byte:02x}")).collect()
}

pub(crate) fn check_context(account: &AccountRecord, request: &Value) -> Result<(), String> {
    if request["context"].as_str() != Some(&account_context(account)) {
        return Err("账号设置有变化，会话读取已停止。".into());
    }
    Ok(())
}

pub fn session_command(path: &Path, request: Value) -> Result<Value, String> {
    let _write = STORE_WRITE.lock().map_err(|_| "账号资料写入不可用。")?;
    let mut store = load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    if !storage::detect_conflicts(&store.accounts).is_empty() {
        return Err("请先处理账号 UUID 归属冲突。".into());
    }
    match request["kind"].as_str() {
        #[cfg(target_os = "ios")]
        Some("preview_cookies" | "parse_cookies" | "prepare_cookie_export") => crate::credentials::cookie_request(&request),
        #[cfg(target_os = "ios")]
        Some("cookie_profile") => crate::credentials::permits_cookie_profile(&store, &request),
        #[cfg(target_os = "ios")]
        Some("get_proxy") => crate::credentials::read_proxy(path, &store, &request),
        #[cfg(target_os = "ios")]
        Some("set_proxy" | "clear_proxy" | "apply_pool") => crate::credentials::proxy_change(path, &mut store, &request),
        #[cfg(target_os = "ios")]
        Some("remove_restored_proxy") => crate::credentials::remove_restored(path, &mut store, &request),
        #[cfg(target_os = "ios")]
        Some("clear_add_reservation") => {
            let uuid = request["reservedUuid"].as_str().and_then(storage::normalize_uuid).ok_or("账号 UUID 无效。")?;
            store.pending_cleanup.retain(|key| key.uuid != uuid);
            write_store(path, &store)?;
            Ok(json!({}))
        }
        Some("add" | "reserve_add") => {
            let provider_id = request["providerId"].as_str().and_then(ProviderId::parse).ok_or("服务标识无效。")?;
            let alias = request["alias"].as_str().unwrap_or_default().trim();
            let timezone = storage::normalize_account_timezone(request["timezone"].as_str().unwrap_or_default())?;
            let language = storage::normalize_account_language(request["language"].as_str().unwrap_or_default())?;
            let key = request["reservedUuid"].as_str().map(|uuid| AccountKey { provider_id, uuid: uuid.into() });
            if key.as_ref().is_some_and(|key| !store.pending_cleanup.contains(key)) {
                return Err("账号资料预留已失效。".into());
            }
            let uuid = if let Some(key) = &key { key.uuid.clone() } else { loop {
                let candidate = Uuid::new_v4().to_string();
                if !store.accounts.iter().any(|a| a.uuid == candidate) && !store.pending_cleanup.iter().any(|a| a.uuid == candidate) {
                    break candidate;
                }
            }};
            #[cfg(target_os = "ios")]
            let route = crate::credentials::add_proxy(path, &store, &request, &uuid)?;
            if request["kind"] == "reserve_add" {
                store.pending_cleanup.push(AccountKey { provider_id, uuid: uuid.clone() });
                write_store(path, &store)?;
                return Ok(json!({ "uuid": uuid }));
            }
            let account = AccountRecord {
                provider_id, uuid, timezone, language,
                alias: if alias.is_empty() { "待登录账号".into() } else { alias.into() },
                auto_alias: alias.is_empty(), created_at_ms: storage::now_ms(),
                auth_state: AuthState::LoggedOut, group: None, last_muse_thread: None,
                fingerprint_settings: Default::default(), fingerprint_history: Vec::new(),
                avatar_url: None, quota_text: None, quota_percent: None, quota_detail: None, quota_observation: None,
                has_unread_reply: false, muse_unread_counts: Default::default(), muse_unread_status: None,
                last_task_reply_at_ms: None, task_notifications: false, task_notice_keys: Vec::new(),
                pending_approval_count: None,
                #[cfg(target_os = "ios")]
                proxy: route.as_ref().map(|(setting, _)| setting.clone()),
                #[cfg(not(target_os = "ios"))]
                proxy: None,
            };
            let spec = session_spec(&account)?;
            #[cfg(target_os = "ios")]
            let staged = crate::credentials::stage_add_secret(path, route.as_ref())?;
            if let Some(key) = key { store.pending_cleanup.retain(|entry| *entry != key); }
            store.accounts.push(account);
            if let Err(error) = write_store(path, &store) {
                #[cfg(target_os = "ios")]
                if let Some((keychain, reference)) = staged { keychain.delete(&reference)?; }
                return Err(error);
            }
            Ok(json!({ "spec": spec, "snapshot": manager_payload(store)? }))
        }
        Some("open") => session_spec(&store.accounts[checked_account(&store, &request)?]),
        #[cfg(target_os = "ios")]
        Some("pageQuotaTarget") => {
            let account = &store.accounts[checked_account(&store, &request)?];
            let mut spec = session_spec(account)?;
            spec["context"] = json!(account_context(account));
            Ok(spec)
        }
        #[cfg(target_os = "ios")]
        Some("applyPageQuota") => {
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            check_context(account, &request)?;
            let previous = account.clone();
            let status = account.apply_page_quota(&request["result"]);
            if *account != previous { write_store(path, &store)?; }
            Ok(json!({ "quota": status, "snapshot": manager_payload(store)? }))
        }
        #[cfg(target_os = "ios")]
        Some("applyNativeQuota" | "applyApprovalCount") => {
            let account = authenticated_account(&store, &request)?;
            check_context(account, &request)?;
            if account.provider_id != ProviderId::Muse { return Err("此操作仅适用于 Muse。".into()); }
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let previous = account.clone();
            if request["kind"] == "applyNativeQuota" {
                let quota = serde_json::from_value::<Option<crate::quota::QuotaSnapshot>>(request["quota"].clone())
                    .map_err(|_| "额度响应无法核对。")?;
                crate::account_services::apply_native_quota(account, quota.as_ref());
            } else {
                account.pending_approval_count = Some(request["count"].as_u64()
                    .and_then(|count| usize::try_from(count).ok()).ok_or("审批数量无法核对。")?);
            }
            if *account != previous { write_store(path, &store)?; }
            manager_payload(store)
        }
        Some("setTaskNotifications") => {
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let enabled = request["enabled"].as_bool().ok_or("任务通知设置无效。")?;
            if account.task_notifications != enabled {
                account.task_notifications = enabled;
                write_store(path, &store)?;
            }
            manager_payload(store)
        }
        #[cfg(target_os = "ios")]
        Some("applyTaskObservation") => {
            let account = authenticated_account(&store, &request)?;
            check_context(account, &request)?;
            if request["automatic"] == true && !account.task_notifications {
                return Err("自动任务检测暂缓".into());
            }
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let previous = account.clone();
            let native = &request["native"];
            let completed: Vec<String> = serde_json::from_value(native["completed"].clone())
                .map_err(|_| "任务完成状态无法核对。")?;
            let pending: Option<Vec<muse_native_client::approvals::ApprovalItem>> = serde_json::from_value(native["pending"].clone())
                .map_err(|_| "待审批状态无法核对。")?;
            let notices = crate::task_monitor::apply(account, request["active"] == true, &completed, pending.as_deref(), storage::now_ms())
                .into_iter().map(|(kind, identifier, approval)| json!({ "kind": kind, "identifier": identifier, "approval": approval }))
                .collect::<Vec<_>>();
            let changed = *account != previous;
            if changed { write_store(path, &store)?; }
            Ok(json!({ "snapshot": if changed { manager_payload(store)? } else { Value::Null }, "notices": notices }))
        }
        Some("queryContext") => {
            let account = authenticated_account(&store, &request)?;
            Ok(json!({ "context": account_context(account) }))
        }
        Some("openThread") => {
            let account = authenticated_account(&store, &request)?;
            let id = request["threadId"].as_str().ok_or("会话标识无效。")?;
            let url = match account.provider_id {
                ProviderId::Muse => format!("https://muse.ai/thread/{}", Uuid::parse_str(id).map_err(|_| "会话标识无效。")?),
                ProviderId::Hark => {
                    check_context(account, &request)?;
                    let main = request["main"].as_bool().ok_or("Hark 会话归属未核验。")?;
                    if id.is_empty() || id.len() > 128 || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b"_-".contains(&b)) {
                        return Err("会话标识无效。".into());
                    }
                    if main { "https://hark.com/chat".into() } else { format!("https://hark.com/project/{id}") }
                }
            };
            let mut spec = session_spec(account)?;
            spec["entryUrl"] = json!(url);
            Ok(spec)
        }
        #[cfg(target_os = "ios")]
        Some("applyUnread") => {
            let account = authenticated_account(&store, &request)?;
            check_context(account, &request)?;
            if account.provider_id != ProviderId::Muse { return Err("此账号不支持前台历史补同步。".into()); }
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let previous = account.clone();
            let result = crate::query::decode_observation(&request["observation"])?;
            crate::muse_sessions::apply_unread(account, result, request["hasHistoryTarget"] == true);
            if *account != previous { write_store(path, &store)?; }
            manager_payload(store)
        }
        #[cfg(target_os = "ios")]
        Some("applyManualUnread") => {
            let account = authenticated_account(&store, &request)?;
            check_context(account, &request)?;
            let count = request["count"].as_u64().ok_or("未读计数格式无效。")?;
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let previous = account.clone();
            account.apply_manual_unread(count);
            if *account != previous { write_store(path, &store)?; }
            manager_payload(store)
        }
        Some("taskReplyDetected") => {
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            account.has_unread_reply = true;
            account.last_task_reply_at_ms = Some(storage::now_ms());
            write_store(path, &store)?;
            manager_payload(store)
        }
        Some("commit" | "identityDetected" | "sessionLoggedOut") => {
            let index = checked_account(&store, &request)?;
            let account = &mut store.accounts[index];
            let changed = match request["kind"].as_str() {
                Some("commit") => {
                    let url = request["url"].as_str().and_then(|raw| Url::parse(raw).ok()).ok_or("会话地址无效。")?;
                    if classify_top_level_url(account.provider_id, &url, false) != NavigationDecision::AllowHttps {
                        return Err("顶层页面来源核验未通过。".into());
                    }
                    let key = AccountKey { provider_id: account.provider_id, uuid: account.uuid.clone() };
                    let thread = if account.provider_id == ProviderId::Muse && matches!(url.host_str(), Some("muse.ai" | "www.muse.ai")) {
                        url.path().trim_end_matches('/').strip_prefix("/thread/").and_then(|id| Uuid::parse_str(id).ok())
                    } else { None };
                    let changed = store.last_committed.as_ref() != Some(&key) || account.has_unread_reply
                        || thread.is_some_and(|id| account.last_muse_thread != Some(id));
                    if let Some(thread) = thread { account.last_muse_thread = Some(thread); }
                    account.has_unread_reply = false;
                    store.last_committed = Some(key);
                    changed
                }
                Some("identityDetected") => {
                    let string = |key: &str| request[key].as_str().map(str::to_owned);
                    account.apply_detected_metadata(
                        string("identity"), string("avatarUrl"), string("quotaText"),
                        request["quotaPercent"].as_u64().and_then(|n| u8::try_from(n).ok()).filter(|n| *n <= 100),
                        request["quotaDetailJson"].as_str().and_then(|raw| serde_json::from_str(raw).ok()),
                    ).0
                }
                _ => {
                    let changed = account.auth_state != AuthState::LoggedOut || account.has_unread_reply || account.quota_detail.is_some()
                        || account.quota_text.is_some() || account.quota_percent.is_some() || account.quota_observation.is_some();
                    account.auth_state = AuthState::LoggedOut;
                    account.has_unread_reply = false;
                    account.quota_detail = None;
                    account.quota_text = None;
                    account.quota_observation = None;
                    account.quota_percent = None;
                    changed
                }
            };
            if changed { write_store(path, &store)?; }
            manager_payload(store)
        }
        _ => Err("会话操作无效。".into()),
    }
}

pub(crate) fn write_store(path: &Path, store: &AccountsStoreFile) -> Result<(), String> {
    let directory = path.parent().ok_or("无法定位账号资料目录。")?;
    fs::create_dir_all(directory).map_err(|_| "无法打开账号资料目录。")?;
    storage::save_store_atomic(path, store).map_err(|_| "无法保存账号资料。".into())
}


#[cfg(target_os = "ios")]
pub(crate) fn record_approval(path: &Path, request: &Value, key: &str, confirm: bool) -> Result<(), String> {
    let _write = STORE_WRITE.lock().map_err(|_| "账号资料写入不可用。")?;
    let mut store = load_store(path).map_err(|_| "无法读取审批台账。")?;
    if !confirm {
        check_context(authenticated_account(&store, request)?, request)?;
    }
    store.apply_approval_attempt(key, confirm)?;
    write_store(path, &store)
}
