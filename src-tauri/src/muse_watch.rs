use muse_native_client::watch::WatchSummary;
use serde::Serialize;
#[cfg(not(target_os = "android"))]
use {
  crate::egress::AccountEgress,
  muse_native_client::{cookie::SessionCookies, gateway::GatewayError, watch::WatchTracker},
  std::time::{Duration, Instant},
  zeroize::Zeroize,
};

/// B1 `chat.subscribe` 探针（Issue #13 #5）：订阅 N 秒，只统计事件数量与去重结果。
/// 不返回任何事件文本、消息 id 或凭据，只给计数，便于真机核验。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WatchProbe {
  pub ok: bool,
  pub phase: String,
  pub seconds: u64,
  pub status: Option<u16>,
  pub summary: WatchSummary,
  pub lines: u64,
  pub non_event: u64,
  pub parse_errors: u64,
  pub type_counts: std::collections::BTreeMap<String, u64>,
  pub error: Option<String>,
  #[serde(skip)]
  pub completed_ids: Vec<String>,
}

#[cfg(not(target_os = "android"))]
pub(crate) async fn watch(egress: &AccountEgress, cookies: &mut SessionCookies, seconds: u64) -> Result<WatchProbe, String> {
    let seconds = seconds.clamp(5, 60);
    if cookies.is_empty() {
      return Ok(WatchProbe {
        ok: false,
        phase: "no_cookies".to_string(),
        seconds,
        status: None,
        summary: WatchSummary::default(),
        lines: 0,
        non_event: 0,
        parse_errors: 0,
        type_counts: Default::default(),
        completed_ids: Vec::new(),
        error: Some("该账号在 Spike App 里还没有 muse.ai 登录态".to_string()),
      });
    }
    let connected = match egress.connect(cookies).await {
      Ok(c) => c,
      Err(e) => {
        cookies.zeroize();
        return Ok(WatchProbe {
          ok: false,
          phase: "connect".to_string(),
          seconds,
          status: None,
          summary: WatchSummary::default(),
          lines: 0,
          non_event: 0,
          parse_errors: 0,
          type_counts: Default::default(),
        completed_ids: Vec::new(),
          error: Some(e.to_string()),
        });
      }
    };
    cookies.zeroize();

    // chat.subscribe 入参：网页端会广告这些能力，其中 delta_stream 决定是否推送文本增量。
    let mut sub = match connected.subscribe().await {
      Ok(s) => s,
      Err(e) => {
        return Ok(WatchProbe {
          ok: false,
          phase: "subscribe".to_string(),
          seconds,
          status: None,
          summary: WatchSummary::default(),
          lines: 0,
          non_event: 0,
          parse_errors: 0,
          type_counts: Default::default(),
        completed_ids: Vec::new(),
          error: Some(e.to_string()),
        });
      }
    };

    let mut tracker = WatchTracker::new();
    let deadline = Instant::now() + Duration::from_secs(seconds);
    let mut error = None;
    let mut lines: u64 = 0;
    let mut non_event: u64 = 0;
    let mut parse_errors: u64 = 0;
    let mut type_counts: std::collections::BTreeMap<String, u64> = Default::default();
    loop {
      let left = deadline.saturating_duration_since(Instant::now());
      if left.is_zero() {
        break;
      }
      match sub.next_line(left).await {
        Ok(Some(line)) => {
          lines += 1;
          match serde_json::from_str::<serde_json::Value>(&line) {
            Ok(v) => {
              let ty = v
                .get("type")
                .and_then(|x| x.as_str())
                .unwrap_or("<none>")
                .to_string();
              *type_counts.entry(ty.clone()).or_insert(0) += 1;
              if ty == "event" {
                let _ = tracker.observe_line(&line);
              } else {
                non_event += 1;
              }
            }
            Err(_) => parse_errors += 1,
          }
        }
        Ok(None) => {
          error = Some("订阅已结束".to_string());
          break;
        }
        // 探针窗口到期：长连接空闲时本来就不会有下一行，属正常结束。
        Err(GatewayError::Timeout(_)) => break,
        Err(e) => {
          error = Some(e.to_string());
          break;
        }
      }
    }
    Ok(WatchProbe {
      ok: error.is_none(),
      phase: "subscribed".to_string(),
      seconds,
      status: sub.status(),
      summary: tracker.summary().clone(),
      lines,
      non_event,
      parse_errors,
      type_counts,
      completed_ids: tracker.live_completed().cloned().collect(),
      error,
    })
}
