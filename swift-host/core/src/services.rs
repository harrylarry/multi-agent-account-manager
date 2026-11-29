use crate::{
    account_services::{self, ApprovalDecisionRequest, ApprovalsProbe, QuotaProbe},
    egress::AccountEgress, probe_cancel::ProbeCancel, providers::ProviderId,
    quota::ActionCache, secrets::Secrets, session, storage,
};
use muse_native_client::cookie::SessionCookies;
use serde_json::{json, Value};
use std::{path::Path, sync::OnceLock, time::Duration};
use uuid::Uuid;

pub(crate) const KINDS: &[&str] = &["nativeQuota", "listApprovals", "decideApproval"];

pub(crate) fn request(
    path: &Path, input: &Value, cookies: SessionCookies, is_cancelled: impl Fn() -> bool,
) -> Result<Value, String> {
    let store = crate::load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    let account = session::authenticated_account(&store, input)?;
    session::check_context(account, input)?;
    if account.provider_id != ProviderId::Muse {
        return Err("此操作仅适用于 Muse。".into());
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
