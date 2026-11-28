use crate::{
    egress::AccountEgress, hark_sessions::Transport, load_store, muse_send, probe_cancel::ProbeCancel,
    product_send::{self, NewConversationResult}, providers::ProviderId, secrets::Secrets,
    send_ledger::SendLedger, session,
};
use muse_native_client::cookie::SessionCookies;
use serde_json::Value;
use std::{path::{Path, PathBuf}, sync::OnceLock, time::Duration};
use uuid::Uuid;

fn ledger_at(folder: &Path) -> Result<&'static SendLedger, String> {
    static LEDGER: OnceLock<(PathBuf, SendLedger)> = OnceLock::new();
    let path = folder.join("send-ledger.json");
    let (open_path, ledger) = LEDGER.get_or_init(|| {
        let (ledger, _) = SendLedger::open(path.clone());
        (path.clone(), ledger)
    });
    if open_path != &path { return Err("应用发送台账目录已变化。".into()); }
    Ok(ledger)
}

pub(crate) fn conversation(
    path: &Path, request: &Value, cookies: SessionCookies, is_cancelled: impl Fn() -> bool,
) -> Result<Value, String> {
    let store = load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    let account = session::authenticated_account(&store, request)?;
    session::check_context(account, request)?;
    let folder = path.parent().ok_or("无法定位应用发送台账。")?;
    let uuid = &account.uuid;
    let text = request["text"].as_str().unwrap_or_default().trim();
    let verify = request["kind"] == "verifyConversation";
    if text.is_empty() || text.chars().count() > 16_000 {
        return serde_json::to_value(NewConversationResult::without_session(if verify { "UNKNOWN" } else { "DEFINITIVELY_FAILED" }))
            .map_err(|_| "无法返回发送结果。".into());
    }
    let ledger = ledger_at(folder)?;
    let secrets = Secrets::new(folder);
    let cancel = ProbeCancel::new();
    let task_id = Uuid::new_v4();
    let (mut token, _guard) = cancel.register_task(uuid, "product_conversation", task_id);
    let route = account.proxy.as_ref();
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()
        .map_err(|_| "原版发送服务不可用。")?;
    let result = runtime.block_on(async {
        let send = Box::pin(async {
            match account.provider_id {
                ProviderId::Muse if verify => {
                    let credentials = async {
                        let header = zeroize::Zeroizing::new(cookies.cookie_header());
                        let egress = AccountEgress::resolve(route, &secrets).map_err(|_| "账号代理不可用。")?;
                        Ok((egress, SessionCookies::from_header(&header)))
                    };
                    let elapsed = Duration::from_millis(request["cookieElapsedMs"].as_u64().unwrap_or(0));
                    product_send::verify_muse(ledger, uuid, text, &mut token, credentials,
                        Duration::from_secs(26).saturating_sub(elapsed)).await
                }
                ProviderId::Muse => {
                    let outcome = muse_send::send_muse_message(async { Ok(cookies) }, ledger, uuid, text,
                        "", None, route, &secrets, token, true).await;
                    product_send::muse_result(ledger, outcome)
                }
                ProviderId::Hark => {
                    let connect = async {
                        if cookies.is_empty() { return Err("缺少 Hark 登录态。".into()); }
                        let timezone = account.timezone.as_deref().unwrap_or("UTC");
                        let egress = AccountEgress::resolve(route, &secrets).map_err(|_| "账号代理不可用。")?;
                        let client = egress.http_client_no_retry(Duration::from_secs(18))
                            .map_err(|_| "无法创建 Hark 账号网络连接。")?;
                        let header = zeroize::Zeroizing::new(cookies.cookie_header());
                        let mut cookie = reqwest::header::HeaderValue::from_str(&header).map_err(|_| "Hark 登录态格式无效。")?;
                        cookie.set_sensitive(true);
                        Ok(Transport { client, cookie, timezone, origin: "https://app.hark.com" })
                    };
                    product_send::send_hark(ledger, uuid, text, verify, &mut token, connect).await
                }
            }
        });
        tokio::pin!(send);
        let cancel_watch = async {
            let mut interval = tokio::time::interval(Duration::from_millis(200));
            loop {
                interval.tick().await;
                if is_cancelled() { return; }
            }
        };
        tokio::select! {
            biased;
            _ = cancel_watch => {
                cancel.cancel_task(uuid, task_id);
                // The original transport classifies cancellation by whether any write started.
                send.await
            }
            result = &mut send => result,
        }
    });
    serde_json::to_value(result).map_err(|_| "无法返回发送结果。".into())
}
