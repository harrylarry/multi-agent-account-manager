use crate::quota;
use serde::Serialize;
#[cfg(not(target_os = "android"))]
use crate::{egress::AccountEgress, probe_cancel::CancelToken, storage};
use muse_native_client::approvals::ApprovalItem;
#[cfg(not(target_os = "android"))]
use muse_native_client::{approvals::{self, parse_pending}, cookie::SessionCookies, transport::{HttpRequest, Service}};
#[cfg(not(target_os = "android"))]
use std::{future::Future, time::Duration};
#[cfg(not(target_os = "android"))]
use zeroize::Zeroize;

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ApprovalDecisionRequest {
  pub(crate) approval_id: String,
  pub(crate) session_scope_id: String,
  pub(crate) expires_at_ms: i64,
  pub(crate) decision: String,
  pub(crate) scope: Option<String>,
  pub(crate) permanent_confirmed: bool,
}

#[cfg(not(target_os = "android"))]
impl ApprovalDecisionRequest {
  pub(crate) fn validate(&self) -> Result<(), String> {
    let request = self;
    if request.approval_id.is_empty() || request.approval_id.len() > 128
      || !request.approval_id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
      || request.session_scope_id.is_empty() || request.session_scope_id.len() > 128
      || !matches!(request.decision.as_str(), "allow_once" | "deny" | "allow_always")
      || (request.decision == "allow_always" && (!request.permanent_confirmed
        || !matches!(request.scope.as_deref(), Some("destination_domain" | "entity"))))
      || (request.decision != "allow_always" && request.scope.is_some())
    {
      return Err("审批选择或标识无效".into());
    }
    Ok(())
  }
}

#[cfg(not(target_os = "android"))]
pub(crate) async fn decide<F: Future<Output = Result<(), String>>>(
  uuid: &str, request: ApprovalDecisionRequest, token: &mut CancelToken,
  credentials: impl Future<Output = Result<(AccountEgress, SessionCookies), String>>,
  check_budget: Duration,
  record: impl Fn(String, bool) -> F,
) -> Result<(), String> {
    request.validate()?;
    let check = async {
      let (egress, cookies) = credentials.await?;
      if cookies.is_empty() { return Err("该账号没有登录态".into()); }
      let mut gateway = egress.connect(&cookies).await.map_err(|_| "无法连接审批服务")?;
      let path = format!("/approvals/{}", request.approval_id);
      let (status, body) = gateway.request(HttpRequest {
        service: Service::Sentinel, verb: "GET".into(), path: path.clone(),
        headers: vec![("x-app-id".into(), "hatch-web".into())], body: Vec::new(),
      }).await.map_err(|_| "无法复查审批")?;
      let detail: serde_json::Value = serde_json::from_slice(&body).map_err(|_| "审批复查响应无法识别")?;
      if !(200..300).contains(&status) || !approvals::validate_pending_decision(
        &detail, &request.approval_id, &request.session_scope_id, request.expires_at_ms,
        storage::now_ms() as i64, &request.decision, request.scope.as_deref(),
      ) {
        return Err("审批状态、会话、期限或授权范围已变化，请刷新核对".into());
      }
      Ok::<_, String>((gateway, path))
    };
    let (mut gateway, path) = tokio::select! {
      biased;
      _ = token.cancelled() => return Err("审批已停止，尚未提交".into()),
      result = tokio::time::timeout(check_budget, Box::pin(check)) =>
        result.map_err(|_| "审批复查超时，尚未提交".to_string())??,
    };

    let key = ring::digest::digest(&ring::digest::SHA256, format!("{}|{}", uuid, request.approval_id).as_bytes());
    let key: String = key.as_ref().iter().map(|byte| format!("{byte:02x}")).collect();
    if storage::now_ms() as i64 >= request.expires_at_ms || token.is_cancelled() {
      return Err("审批已停止或过期，尚未提交".into());
    }
    record(key.clone(), false).await?;
    let mut body = serde_json::json!({
      "approval_id": request.approval_id, "decision": request.decision,
      "notification_channel":"ui", "reason": null, "expires_at_ms": null, "expected_message_revision": null,
    });
    if let Some(scope) = request.scope {
      body["always_scope"] = scope.clone().into();
      body["allow_always_scope"] = scope.into();
    }
    let sent = tokio::select! {
      biased;
      _ = token.cancelled() => return Err("审批结果未知，请打开会话核对".into()),
      result = tokio::time::timeout(std::time::Duration::from_secs(20), gateway.request(HttpRequest {
        service: Service::Sentinel, verb: "POST".into(), path: format!("{path}/decide"),
        headers: vec![("Content-Type".into(), "application/json".into()), ("x-app-id".into(), "hatch-web".into())],
        body: serde_json::to_vec(&body).map_err(|_| "无法编码审批选择")?,
      })) => result,
    };
    let Ok(Ok((status, response))) = sent else {
      return Err("审批结果未知，请打开会话核对".into());
    };
    let acknowledged = serde_json::from_slice(&response).ok().is_some_and(|response| approvals::confirms_decision(
      &response, &request.approval_id, &request.decision,
    ));
    if !(200..300).contains(&status) || !acknowledged {
      return Err("审批结果未知，请打开会话核对".into());
    }
    record(key, true).await.map_err(|_| "审批结果未知，请打开会话核对".into())
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalsProbe {
  pub ok: bool,
  pub phase: String,
  pub status: Option<u16>,
  pub count: usize,
  pub items: Vec<ApprovalItem>,
  pub error: Option<String>,
}

#[cfg(target_os = "ios")]
impl ApprovalsProbe {
  pub(crate) fn pending_count(&self, now: i64) -> Option<usize> {
    self.ok.then(|| self.items.iter().filter(|item| item.status == "pending"
      && (item.expires_at_ms == 0 || item.expires_at_ms > now)).count())
  }
}

#[cfg(not(target_os = "android"))]
pub(crate) async fn list_approvals(egress: &AccountEgress, cookies: &mut SessionCookies) -> Result<ApprovalsProbe, String> {
    if cookies.is_empty() {
      return Ok(ApprovalsProbe {
        ok: false, phase: "no_cookies".to_string(), status: None, count: 0,
        items: Vec::new(), error: Some("该账号还没有 muse.ai 登录态".to_string()),
      });
    }
    let mut connected = match egress.connect(cookies).await {
      Ok(c) => c,
      Err(e) => {
        cookies.zeroize();
        return Ok(ApprovalsProbe {
          ok: false, phase: "connect".to_string(), status: None, count: 0,
          items: Vec::new(), error: Some(e.to_string()),
        });
      }
    };
    cookies.zeroize();

    let req = HttpRequest {
      service: Service::Sentinel,
      verb: "GET".to_string(),
      path: "/approvals".to_string(),
      headers: vec![
        ("x-request-id".to_string(), uuid::Uuid::new_v4().to_string()),
        ("x-app-id".to_string(), "hatch-web".to_string()),
        ("Accept-Language".to_string(), "en-US".to_string()),
      ],
      body: Vec::new(),
    };
    let (status, body) = match connected.request(req).await {
      Ok(r) => r,
      Err(e) => {
        return Ok(ApprovalsProbe {
          ok: false, phase: "request".to_string(), status: None, count: 0,
          items: Vec::new(), error: Some(e.to_string()),
        });
      }
    };
    let _ = tokio::time::timeout(Duration::from_secs(2), connected.close()).await;
    if !(200..300).contains(&status) {
      return Ok(ApprovalsProbe {
        ok: false, phase: "http".to_string(), status: Some(status), count: 0,
        items: Vec::new(), error: Some(format!("egress.approvals HTTP {status}")),
      });
    }
    let json: serde_json::Value = match serde_json::from_slice(&body) {
      Ok(v) => v,
      Err(e) => {
        return Ok(ApprovalsProbe {
          ok: false, phase: "parse".to_string(), status: Some(status), count: 0,
          items: Vec::new(), error: Some(format!("响应不是 JSON: {e}")),
        });
      }
    };
    let Some(list) = parse_pending(&json) else {
      return Ok(ApprovalsProbe {
        ok: false, phase: "schema".to_string(), status: Some(status), count: 0,
        items: Vec::new(), error: Some("无法确认审批列表格式".to_string()),
      });
    };
    Ok(ApprovalsProbe {
      ok: true,
      phase: "ready".to_string(),
      status: Some(status),
      count: list.len(),
      items: list,
      error: None,
    })
}

/// B3：只读拉一次额度（Server Action 冷发现 + 重试），失败时带每步诊断。
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QuotaProbe {
  pub ok: bool,
  pub quota: Option<quota::QuotaSnapshot>,
  pub diag: Vec<String>,
  pub error: Option<String>,
}

#[cfg(not(target_os = "android"))]
pub(crate) async fn fetch_native_quota(
  cache: &quota::ActionCache, egress: &AccountEgress, client: &reqwest::Client, cookie: &str,
) -> QuotaProbe {
  let cached = cache.get();
  let (result, mut diag) = quota::fetch_quota_v2(client, cookie, cached.as_deref()).await;
  if egress.is_proxy() {
    diag.insert(0, format!("出站：经代理 {}", egress.display));
  }
  if let Some(c) = cached.as_deref() {
    diag.insert(0, format!("使用缓存 action {}", &c[..8.min(c.len())]));
  }
  match result {
    Ok(q) => {
      cache.set(q.action_id.clone());
      QuotaProbe {
        ok: true,
        quota: Some(q),
        diag,
        error: None,
      }
    }
    Err(e) => {
      // 会话失效时清缓存，避免继续用过期 id 打上游。
      if matches!(e, quota::QuotaError::SessionExpired) {
        cache.set(None);
      }
      QuotaProbe {
        ok: false,
        quota: None,
        diag,
        error: Some(e.to_string()),
      }
    }
  }
}

use crate::storage::AccountRecord;
#[cfg(not(target_os = "android"))]
pub(crate) fn apply_native_quota(record: &mut AccountRecord, result: Option<&crate::quota::QuotaSnapshot>) {
    if let Some(quota) = result {
      record.quota_observation = Some(crate::storage::QuotaObservation {
        source: "native".into(),
        window: quota.window.clone(),
        percent_used: quota.usage_observed.then_some(quota.percent_used as u8),
        resets_at_ms: u64::try_from(quota.resets_at_ms).ok().filter(|value| *value > 0),
        checked_at_ms: crate::storage::now_ms(),
        stale: false,
      });
      if quota.usage_observed {
        record.quota_text = Some(format!("已用 {}%", quota.percent_used));
        record.quota_percent = u8::try_from(100 - quota.percent_used.clamp(0, 100)).ok();
        if let Some(detail) = &mut record.quota_detail {
          if !quota.tier.is_empty() { detail.plan_label.clone_from(&quota.tier); }
          detail.plan_value = format!("已用 {}%", quota.percent_used);
          detail.plan_used_percent = u8::try_from(quota.percent_used).ok();
        }
      }
    } else if let Some(observation) = &mut record.quota_observation {
      observation.stale = true;
    }
  }
