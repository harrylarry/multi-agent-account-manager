use crate::{egress::AccountEgress, encode_response, hark_sessions, load_store, muse_sessions, secrets::Secrets, session};
use muse_native_client::cookie::{SessionCookie, SessionCookies};
use serde_json::{json, Value};
use std::{ffi::{c_char, CStr}, path::Path, ptr, time::Duration};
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

fn request(path: &Path, input: &Value, cookies: &SessionCookies) -> Result<Value, String> {
    let store = load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    let account = session::authenticated_account(&store, input)?;
    session::check_context(account, input)?;
    let folder = path.parent().ok_or("无法定位账号资料目录。")?;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|_| "会话网络服务不可用。")?;
    let kind = input["kind"].as_str().ok_or("会话读取操作无效。")?;
    let open_project = kind == "verifyHarkThread";
    let history = kind == "history";
    let provider = account.provider_id;
    let muse = provider == crate::providers::ProviderId::Muse;
    if (history && !muse) || (open_project && muse) || !matches!(kind, "history" | "verifyHarkThread" | "list") {
        return Err("会话读取操作无效。".into());
    }
    let thread = input["threadId"].as_str();
    let deadline = Duration::from_secs(if history { 18 } else if muse { 35 } else { 25 });
    let result = runtime.block_on(async {
        tokio::time::timeout(deadline, Box::pin(async {
            if cookies.is_empty() { return Err("没有可用的账号登录态。".into()); }
            let egress = AccountEgress::resolve(account.proxy.as_ref(), &Secrets::new(folder))
                .map_err(|_| "账号代理配置或凭据不可用，已停止会话读取。".to_owned())?;
            if history {
                let mut timing = muse_sessions::BadgeTiming::default();
                let thread = thread.and_then(|id| Uuid::parse_str(id).ok());
                let parked_at = input["parkedAtMs"].as_u64().filter(|time| *time > 0).ok_or("前台历史时间无效。")?;
                let (counts, completed, state) = muse_sessions::fetch_unread(
                    &egress, cookies, thread, input["primary"] == true, parked_at, &mut timing,
                ).await?;
                return Ok(json!({ "counts": counts, "completed": completed, "state": state }));
            }
            if muse {
                return Ok(json!({ "items": muse_sessions::fetch(&egress, cookies).await? }));
            }
            let client = egress.http_client_no_retry(Duration::from_secs(18))
                .map_err(|_| "无法创建 Hark 账号网络连接。".to_owned())?;
            let header = zeroize::Zeroizing::new(cookies.cookie_header());
            let mut cookie = reqwest::header::HeaderValue::from_str(&header).map_err(|_| "Hark 登录态格式无效。")?;
            cookie.set_sensitive(true);
            let transport = hark_sessions::Transport {
                client, cookie, timezone: account.timezone.as_deref().unwrap_or("UTC"), origin: "https://app.hark.com",
            };
            if open_project {
                let main = hark_sessions::project_is_main(&transport, thread.ok_or("缺少 Hark 项目标识。")?).await?;
                return Ok(json!({ "main": main }));
            }
            Ok(json!({ "items": hark_sessions::list_projects(&transport).await? }))
        })).await
    });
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

#[no_mangle]
pub unsafe extern "C" fn diehao_manager_query(
    path: *const c_char, input: *const c_char, cookie_pairs: *const c_char,
) -> *mut c_char {
    if path.is_null() || input.is_null() || cookie_pairs.is_null() { return ptr::null_mut(); }
    encode_response((|| {
        let path = CStr::from_ptr(path).to_str().map_err(|_| "账号资料路径无效。")?;
        let input = serde_json::from_slice(CStr::from_ptr(input).to_bytes()).map_err(|_| "会话读取请求无效。")?;
        let raw: Vec<(String, String)> = serde_json::from_slice(CStr::from_ptr(cookie_pairs).to_bytes())
            .map_err(|_| "账号登录态格式无效。")?;
        let cookies = SessionCookies {
            cookies: raw.into_iter().map(|(name, value)| SessionCookie { name, value }).collect(),
        };
        request(Path::new(path), &input, &cookies)
    })())
}
