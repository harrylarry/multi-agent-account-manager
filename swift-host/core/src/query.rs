use crate::{egress::AccountEgress, encode_response, hark_sessions, load_store, muse_sessions, secrets::Secrets, session};
use muse_native_client::cookie::{SessionCookie, SessionCookies};
use serde_json::{json, Value};
use std::{ffi::{c_char, c_void, CStr}, path::Path, ptr, time::Duration};
use uuid::Uuid;

type Observation = Result<Result<muse_sessions::UnreadObservation, String>, ()>;

fn history_status(status: &str) -> Option<&'static str> {
    match status {
        "history_completed" => Some("history_completed"),
        "history_no_completion" => Some("history_no_completion"),
        "history_unavailable" => Some("history_unavailable"),
        "no_thread" => Some("no_thread"),
        _ => None,
    }
}

pub(crate) fn decode_observation(value: &Value) -> Result<Observation, String> {
    match value["state"].as_str() {
        Some("timeout") => Ok(Err(())),
        Some("network_or_protocol") => Ok(Ok(Err("前台历史补同步未完成。".into()))),
        Some(state) => {
            let status = history_status(state).ok_or("前台历史状态无效。")?;
            let counts = serde_json::from_value(value["counts"].clone()).map_err(|_| "未读计数格式无效。")?;
            let completed = serde_json::from_value(value["completed"].clone()).map_err(|_| "历史完成标识格式无效。")?;
            Ok(Ok(Ok((counts, completed, status))))
        }
        None => Err("缺少前台历史状态。".into()),
    }
}

fn request(path: &Path, input: &Value, cookies: &SessionCookies, is_cancelled: impl Fn() -> bool) -> Result<Value, String> {
    let store = load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    let account = session::authenticated_account(&store, input)?;
    session::check_context(account, input)?;
    let folder = path.parent().ok_or("无法定位账号资料目录。")?;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|_| "会话网络服务不可用。")?;
    let kind = input["kind"].as_str().ok_or("会话读取操作无效。")?;
    let open_project = kind == "verifyHarkThread";
    let history = kind == "history";
    let unread = kind == "unreadCount";
    let provider = account.provider_id;
    let muse = provider == crate::providers::ProviderId::Muse;
    if (history && !muse) || (open_project && muse) || !matches!(kind, "history" | "verifyHarkThread" | "list" | "unreadCount") {
        return Err("会话读取操作无效。".into());
    }
    let thread = input["threadId"].as_str();
    let budget = Duration::from_secs(if history { 18 } else if unread { 20 } else if muse { 35 } else { 25 });
    let deadline = budget.saturating_sub(Duration::from_millis(input["cookieElapsedMs"].as_u64().unwrap_or(0)));
    let timezone = account.timezone.as_deref().or_else(|| input["timezone"].as_str()).unwrap_or("UTC");
    if timezone.is_empty() || timezone.len() > 96
        || !timezone.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"/_+-".contains(&byte))
    {
        return Err("时区格式无效。".into());
    }
    let result = runtime.block_on(async {
        let query = tokio::time::timeout(deadline, Box::pin(async {
            if cookies.is_empty() { return Err("没有可用的账号登录态。".into()); }
            let egress = AccountEgress::resolve(account.proxy.as_ref(), &Secrets::new(folder))
                .map_err(|_| "账号代理配置或凭据不可用，已停止会话读取。".to_owned())?;
            if muse {
                let header = zeroize::Zeroizing::new(cookies.cookie_header());
                let cookies = SessionCookies::from_header(&header);
                if history {
                    let mut timing = muse_sessions::BadgeTiming::default();
                    let thread = thread.and_then(|id| Uuid::parse_str(id).ok());
                    let parked_at = input["parkedAtMs"].as_u64().filter(|time| *time > 0).ok_or("前台历史时间无效。")?;
                    let (counts, completed, state) = muse_sessions::fetch_unread(
                        &egress, &cookies, thread, input["primary"] == true, parked_at, &mut timing,
                    ).await?;
                    return Ok(json!({ "counts": counts, "completed": completed, "state": state }));
                }
                return if unread {
                    let count = muse_sessions::fetch_unread_total(&egress, &cookies).await?
                        .ok_or("服务未返回可核验的计数")?;
                    Ok(json!({ "count": count }))
                } else {
                    Ok(json!({ "items": muse_sessions::fetch(&egress, &cookies).await? }))
                };
            }
            let client = egress.http_client_no_retry(Duration::from_secs(18))
                .map_err(|_| "无法创建 Hark 账号网络连接。".to_owned())?;
            let header = zeroize::Zeroizing::new(cookies.cookie_header());
            let mut cookie = reqwest::header::HeaderValue::from_str(&header).map_err(|_| "Hark 登录态格式无效。")?;
            cookie.set_sensitive(true);
            let transport = hark_sessions::Transport {
                client, cookie, timezone, origin: "https://app.hark.com",
            };
            if open_project {
                let main = hark_sessions::project_is_main(&transport, thread.ok_or("缺少 Hark 项目标识。")?).await?;
                return Ok(json!({ "main": main }));
            }
            if unread {
                let count = hark_sessions::fetch_unread_total(&transport).await?
                    .ok_or("服务未返回可核验的计数")?;
                return Ok(json!({ "count": count }));
            }
            Ok(json!({ "items": hark_sessions::list_projects(&transport).await? }))
        }));
        let cancellation = async {
            let mut interval = tokio::time::interval(Duration::from_millis(200));
            loop {
                interval.tick().await;
                if is_cancelled() { return; }
            }
        };
        tokio::select! {
            biased;
            _ = cancellation => Err("会话读取已停止。".to_string()),
            value = query => Ok(value),
        }
    })?;
    let current = load_store(path).map_err(|_| "无法重新核对原版账号资料。")?;
    session::check_context(session::authenticated_account(&current, input)?, input)?;
    match result {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(_)) if history => Ok(json!({ "state": "network_or_protocol" })),
        Err(_) if history => Ok(json!({ "state": "timeout" })),
        Ok(Err(error)) => Err(error),
        Err(_) => Err("会话读取超时。".into()),
    }
}

/// The strings and cancellation context must remain valid until this call returns.
#[no_mangle]
pub unsafe extern "C" fn diehao_manager_query(
    path: *const c_char, input: *const c_char, cookie_pairs: *const c_char,
    context: *mut c_void, is_cancelled: Option<unsafe extern "C" fn(*mut c_void) -> bool>,
) -> *mut c_char {
    if path.is_null() || input.is_null() || cookie_pairs.is_null() { return ptr::null_mut(); }
    encode_response((|| {
        let path = CStr::from_ptr(path).to_str().map_err(|_| "账号资料路径无效。")?;
        let input: Value = serde_json::from_slice(CStr::from_ptr(input).to_bytes()).map_err(|_| "会话读取请求无效。")?;
        let raw: Vec<(String, String)> = serde_json::from_slice(CStr::from_ptr(cookie_pairs).to_bytes())
            .map_err(|_| "账号登录态格式无效。")?;
        let cookies = SessionCookies {
            cookies: raw.into_iter().map(|(name, value)| SessionCookie { name, value }).collect(),
        };
        let cancelled = || is_cancelled.is_some_and(|callback| callback(context));
        let path = Path::new(path);
        match input["kind"].as_str() {
            Some("manage_pool" | "pool_credentials" | "measure_account" | "measure_entry") =>
                crate::credentials::query(path, &input, cancelled),
            Some("sendConversation" | "verifyConversation") => crate::send::conversation(path, &input, cookies, cancelled),
            Some(kind) if crate::services::KINDS.contains(&kind) => crate::services::request(path, &input, cookies, cancelled),
            _ => request(path, &input, &cookies, cancelled),
        }
    })())
}
