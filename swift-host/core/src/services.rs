use crate::{
    account_services::{self, ApprovalDecisionRequest, ApprovalsProbe, QuotaProbe},
    egress::AccountEgress, probe_cancel::ProbeCancel, providers::ProviderId,
    quota::ActionCache, secrets::Secrets, session, storage, task_monitor,
};
use muse_native_client::cookie::SessionCookies;
use serde_json::{json, Value};
use std::{path::Path, sync::OnceLock, time::Duration};
use uuid::Uuid;

pub(crate) const KINDS: &[&str] = &["nativeQuota", "listApprovals", "decideApproval", "observeTasks"];

pub(crate) fn request(
    path: &Path, input: &Value, cookies: SessionCookies, is_cancelled: impl Fn() -> bool,
) -> Result<Value, String> {
    let store = crate::load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    let account = session::authenticated_account(&store, input)?;
    session::check_context(account, input)?;
    let tasks = input["kind"] == "observeTasks";
    if !tasks && account.provider_id != ProviderId::Muse {
        return Err("此操作仅适用于 Muse。".into());
    }
    if tasks && input["automatic"] == true && !account.task_notifications {
        return Err("自动任务检测暂缓".into());
    }
    let folder = path.parent().ok_or("无法定位账号资料目录。")?;
    let secrets = Secrets::new(folder);
    let route = || AccountEgress::resolve(account.proxy.as_ref(), &secrets)
        .map_err(|_| "账号代理配置或凭据不可用，已停止请求。".to_owned());
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()
        .map_err(|_| "原版服务不可用。")?;
    let elapsed = Duration::from_millis(input["cookieElapsedMs"].as_u64().unwrap_or(0));
    let uuid = &account.uuid;
    let cancel = ProbeCancel::new();
    let id = Uuid::new_v4();
    let (mut token, _guard) = cancel.register_task(uuid, "quota_or_approval", id);
    runtime.block_on(async {
        let run = Box::pin(async {
            match input["kind"].as_str() {
                Some("observeTasks") => {
                    let (tier, seconds) = task_monitor::tier(input["tier"].as_str())?;
                    let timezone = account.timezone.as_deref().or_else(|| input["timezone"].as_str()).unwrap_or_default();
                    if timezone.is_empty() || timezone.len() > 96
                        || !timezone.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"/_+-".contains(&byte)) {
                        return Err("系统时区格式无效".into());
                    }
                    let observe = async {
                        let Ok(egress) = route() else { return (None, Vec::new()); };
                        if cookies.is_empty() { return (None, Vec::new()); }
                        if account.provider_id == ProviderId::Muse {
                            let mut cookies = cookies.clone();
                            return task_monitor::muse_result(crate::muse_watch::watch(&egress, &mut cookies, seconds).await);
                        }
                        let Ok(client) = egress.http_client_no_retry(Duration::from_secs(18)) else { return (None, Vec::new()); };
                        let header = zeroize::Zeroizing::new(cookies.cookie_header());
                        let Ok(mut cookie) = reqwest::header::HeaderValue::from_str(&header) else { return (None, Vec::new()); };
                        cookie.set_sensitive(true);
                        let report = crate::hark_native::run_probe(client, cookie, timezone, "https://app.hark.com", false).await;
                        (report.task_status(), report.completed_ids)
                    };
                    let approvals = async {
                        if account.provider_id != ProviderId::Muse || !account.task_notifications { return None; }
                        let mut cookies = cookies.clone();
                        let result = account_services::list_approvals(&route().ok()?, &mut cookies).await.ok()?;
                        result.ok.then(|| task_monitor::pending(result.items, storage::now_ms() as i64))
                    };
                    let ((activity, completed), pending) = tokio::select! {
                        biased;
                        _ = token.cancelled() => return Err("账号出站配置已变化，已停止检测".into()),
                        result = tokio::time::timeout(Duration::from_secs(32).saturating_sub(elapsed),
                            Box::pin(async { tokio::join!(observe, approvals) })) => result.unwrap_or_default(),
                    };
                    Ok(json!({ "activity": activity, "completed": completed, "pending": pending, "tier": tier }))
                }
                Some("nativeQuota") => {
                    static CACHE: OnceLock<ActionCache> = OnceLock::new();
                    let quota = async {
                        let egress = route()?;
                        let client = egress.http_client(Duration::from_secs(15), false)
                            .map_err(|_| "额度 HTTP 客户端不可用。")?;
                        if cookies.is_empty() { return Err("该账号没有 Muse 登录态。".into()); }
                        let header = zeroize::Zeroizing::new(cookies.cookie_header());
                        Ok::<_, String>(account_services::fetch_native_quota(
                            CACHE.get_or_init(ActionCache::default), &egress, &client, &header,
                        ).await)
                    };
                    let result = tokio::select! {
                        biased;
                        _ = token.cancelled() => return Err("已停止额度请求。".into()),
                        value = tokio::time::timeout(Duration::from_secs(60).saturating_sub(elapsed), Box::pin(quota)) => {
                            value.unwrap_or_else(|_| Err("额度查询超时。".into()))
                        }
                    };
                    let result = result.unwrap_or_else(|error| QuotaProbe {
                        ok: false, quota: None, diag: Vec::new(), error: Some(error),
                    });
                    serde_json::to_value(result).map_err(|_| "无法返回额度结果。".into())
                }
                Some("listApprovals") => {
                    let mut cookies = cookies;
                    let result: ApprovalsProbe = tokio::select! {
                        biased;
                        _ = token.cancelled() => return Err("审批查询已停止。".into()),
                        value = tokio::time::timeout(Duration::from_secs(60).saturating_sub(elapsed),
                            Box::pin(async { account_services::list_approvals(&route()?, &mut cookies).await })
                        ) => value.map_err(|_| "审批查询超时。")??,
                    };
                    let count = result.pending_count(storage::now_ms() as i64);
                    Ok(json!({ "result": result, "count": count }))
                }
                Some("decideApproval") => {
                    let request: ApprovalDecisionRequest = serde_json::from_value(input["decision"].clone())
                        .map_err(|_| "审批选择或标识无效。")?;
                    let credentials = async {
                        let header = zeroize::Zeroizing::new(cookies.cookie_header());
                        Ok((route()?, SessionCookies::from_header(&header)))
                    };
                    account_services::decide(uuid, request, &mut token, credentials,
                        Duration::from_secs(40).saturating_sub(elapsed),
                        |key, confirm| async move { session::record_approval(path, input, &key, confirm) },
                    ).await?;
                    Ok(json!({}))
                }
                _ => Err("原版服务请求无效。".into()),
            }
        });
        tokio::pin!(run);
        let cancelled = async {
            let mut tick = tokio::time::interval(Duration::from_millis(200));
            loop {
                tick.tick().await;
                if is_cancelled() { return; }
            }
        };
        tokio::select! {
            biased;
            _ = cancelled => {
                cancel.cancel_task(uuid, id);
                run.await
            }
            result = &mut run => result,
        }
    })
}
