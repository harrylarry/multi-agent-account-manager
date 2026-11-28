use crate::{secrets::Secrets, storage::ProxySetting};
use muse_native_client::cookie::SessionCookies;
#[cfg(not(target_os = "android"))]
use muse_native_client::gateway::GatewayError;
use serde::Serialize;
#[cfg(not(target_os = "android"))]
use {std::time::Duration, zeroize::Zeroize};

/// B4 发送结果（字段与前端契约一致）。
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SendOutcome {
  pub ok: bool,
  pub status: String,
  pub send_id: String,
  pub ack: Option<serde_json::Value>,
  pub session_id: Option<String>,
  pub error: Option<String>,
}

pub async fn send_muse_message(
  fetch_cookies: impl std::future::Future<Output = Result<SessionCookies, String>>,
  ledger: &crate::send_ledger::SendLedger,
  uuid: &str,
  text: &str,
  node_id: &str,
  session_id: Option<&str>,
  setting: Option<&ProxySetting>,
  secrets: &Secrets,
  mut cancel_token: crate::probe_cancel::CancelToken,
  new_conversation: bool,
) -> SendOutcome {
  use crate::send_ledger::SendError;
  let conversation = session_id.unwrap_or("new");
  let prepared = if new_conversation {
    ledger.begin_new_muse_conversation(uuid, text)
  } else {
    ledger.begin(uuid, conversation, text)
  };
  let send_id = match prepared {
    Ok(id) => id,
    Err(SendError::Busy(existing)) => {
      return SendOutcome {
        ok: false,
        status: "BUSY".to_string(),
        send_id: existing,
        ack: None,
        session_id: session_id.map(str::to_string),
        error: Some("该账号已有一条发送在进行中（不排队）".to_string()),
      }
    }
    Err(SendError::Unknown(e)) => {
      return SendOutcome {
        ok: false,
        status: "ERROR".to_string(),
        send_id: String::new(),
        ack: None,
        session_id: None,
        error: Some(e),
      }
    }
  };

  #[cfg(target_os = "android")]
  {
    let _ = (fetch_cookies, node_id, text, setting, secrets, &mut cancel_token);
    ledger.fail(&send_id, "Android 不可用".to_string());
    return SendOutcome {
      ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
      ack: None, session_id: session_id.map(str::to_string),
      error: Some("发送探针在 Android 上不可用".to_string()),
    };
  }

  #[cfg(not(target_os = "android"))]
  {
    let fetched = tokio::select! {
      biased;
      _ = cancel_token.cancelled() => {
        ledger.fail(&send_id, "用户取消".to_string());
        return SendOutcome {
          ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
          ack: None, session_id: session_id.map(str::to_string),
          error: Some("用户取消（未发送）".to_string()),
        };
      }
      result = tokio::time::timeout(Duration::from_secs(15), fetch_cookies) => result,
    };
    let mut cookies = match fetched {
      Err(_) => {
        ledger.fail(&send_id, "取 cookie 超时".to_string());
        return SendOutcome {
          ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
          ack: None, session_id: session_id.map(str::to_string),
          error: Some("取 muse.ai 会话 cookie 超时（15 秒）".to_string()),
        };
      }
      Ok(Ok(c)) => c,
      Ok(Err(e)) => {
        ledger.fail(&send_id, e.clone());
        return SendOutcome {
          ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
          ack: None, session_id: session_id.map(str::to_string), error: Some(e),
        };
      }

    };
    if cookies.is_empty() {
      ledger.fail(&send_id, "无登录态".to_string());
      return SendOutcome {
        ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
        ack: None, session_id: session_id.map(str::to_string),
        error: Some("该账号还没有 muse.ai 登录态".to_string()),
      };
    }

    // 后端取消：用户停止后不再发出这条消息。
    if cancel_token.check() {
      cookies.zeroize();
      ledger.fail(&send_id, "用户取消".to_string());
      return SendOutcome {
        ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
        ack: None, session_id: session_id.map(str::to_string),
        error: Some("用户取消（未发送）".to_string()),
      };
    }

    // 账号级出站策略：启用代理时全程走代理，解析失败也不得退回直连。
    let egress = match crate::egress::AccountEgress::resolve(setting, secrets) {
      Ok(e) => e,
      Err(e) => {
        cookies.zeroize();
        ledger.fail(&send_id, e.to_string());
        return SendOutcome {
          ok: false, status: "DEFINITIVELY_FAILED".to_string(), send_id,
          ack: None, session_id: session_id.map(str::to_string),
          error: Some(e.to_string()),
        };
      }
    };
    let setup = async {
      let mut gateway = egress.connect(&cookies).await.map_err(|e| e.to_string())?;
      let target = match session_id {
        Some(id) if !id.trim().is_empty() => id.to_string(),
        _ => allocate_isolated_session(&mut gateway).await?,
      };
      Ok::<_, String>((gateway, target))
    };
    let ready = tokio::select! {
      res = tokio::time::timeout(Duration::from_secs(60), setup) => match res {
        Ok(res) => res,
        Err(_) => Err("建立发送连接或隔离会话超时".to_string()),
      },
      _ = cancel_token.cancelled() => Err("用户取消（尚未发送）".to_string()),
    };
    cookies.zeroize();
    let (connected, target_session) = match ready {
      Ok(ready) => ready,
      Err(error) => {
        ledger.fail(&send_id, error.clone());
        return SendOutcome {
          ok: false,
          status: "DEFINITIVELY_FAILED".to_string(),
          send_id,
          ack: None,
          session_id: session_id.map(str::to_string),
          error: Some(error),
        };
      }
    };
    if ledger
      .mark_in_flight_in(&send_id, Some(&target_session))
      .is_err()
    {
      let detail = "发送台账无法持久化，尚未发送".to_string();
      ledger.fail(&send_id, detail.clone());
      return SendOutcome {
        ok: false,
        status: "DEFINITIVELY_FAILED".to_string(),
        send_id,
        ack: None,
        session_id: Some(target_session),
        error: Some(detail),
      };
    }

    // 发送用一次性连接：mark_in_flight 之后所有权交给 send_message。
    // 取消令牌直接传给发送侧：写入每一帧之间、等 ack 时都能中断，
    // 并带回「已经写了几帧」，而不是在外面 select! 里丢掉这个信息。
    let tracked = connected
      .send_message_cancellable(
        text,
        node_id,
        Some(&target_session),
        Duration::from_secs(30),
        Some(cancel_token.receiver()),
      )
      .await;
    finish_send(ledger, send_id, session_id, &target_session, new_conversation, tracked)
  }
}

#[cfg(not(target_os = "android"))]
fn finish_send(
  ledger: &crate::send_ledger::SendLedger, send_id: String, session_id: Option<&str>, target_session: &str,
  new_conversation: bool, tracked: muse_native_client::chat_send::SendAttemptResult,
) -> SendOutcome {
  if matches!(tracked.outcome, Err(GatewayError::Cancelled)) {
    // 取消发生在发送阶段：只要进入过网络写入就可能已发出，按 UNKNOWN 记账，绝不重发。
    let detail = if tracked.on_wire {
      format!(
        "发送阶段被用户取消（已进入网络写入，完成 {} 帧；结果不明，未重发）",
        tracked.wrote_frames
      )
    } else {
      "发送阶段被用户取消（尚未进入网络写入，未重发）".to_string()
    };
    let status = if tracked.on_wire {
      ledger.mark_unknown(&send_id, detail.clone());
      "UNKNOWN"
    } else {
      ledger.fail(&send_id, detail.clone());
      "DEFINITIVELY_FAILED"
    };
    return SendOutcome {
      ok: false,
      status: status.to_string(),
      send_id,
      ack: None,
      session_id: session_id.map(str::to_string),
      error: Some(detail),
    };
  }
  match tracked.outcome {
    Ok(ack) => {
      let session_verified = ack.session_id.as_deref() == Some(target_session);
      if new_conversation && !session_verified {
        ledger.mark_unknown(&send_id, "ACK 未确认目标会话".into());
      } else {
        ledger.confirm(&send_id);
      }
      SendOutcome {
        ok: session_verified,
        status: if new_conversation && !session_verified { "UNKNOWN" } else { "CONFIRMED" }.to_string(),
        send_id,
        ack: Some(ack.raw),
        session_id: ack.session_id,
        error: (!session_verified).then(|| "发送已确认，但 ACK 未确认目标会话".to_string()),
      }
    }
    Err(e) => {
      // 只要进入过网络写入（哪怕一帧都没写完、写了一半就断），上游就可能
      // 已经收到，只能 UNKNOWN。确认没进入写入阶段的失败才是明确失败。
      let detail = if tracked.on_wire {
        format!(
          "请求已进入网络写入（完成 {} 帧）但未拿到 ack（结果不明，未重发）: {e}",
          tracked.wrote_frames
        )
      } else {
        format!("请求在进入网络写入前失败: {e}")
      };
      if tracked.on_wire {
        ledger.mark_unknown(&send_id, detail.clone());
        SendOutcome {
          ok: false,
          status: "UNKNOWN".to_string(),
          send_id,
          ack: None,
          session_id: session_id.map(str::to_string),
          error: Some(detail),
        }
      } else {
        ledger.fail(&send_id, detail.clone());
        SendOutcome {
          ok: false,
          status: "DEFINITIVELY_FAILED".to_string(),
          send_id,
          ack: None,
          session_id: session_id.map(str::to_string),
          error: Some(detail),
        }
      }
    }
  }
}

#[cfg(not(target_os = "android"))]
pub(crate) async fn allocate_isolated_session(
  gateway: &mut crate::egress::AccountGateway,
) -> Result<String, String> {
  use muse_native_client::chat_send::{
    listed_session_ids, session_list_request, start_session_request, started_session_id,
  };

  let (status, body) = gateway
    .request(session_list_request())
    .await
    .map_err(|e| safe_gateway_status(&e))?;
  let previous = listed_session_ids(status, &body).map_err(|e| e.to_string())?;
  let (status, body) = gateway
    .request(start_session_request())
    .await
    .map_err(|e| safe_gateway_status(&e))?;
  let created = started_session_id(status, &body).map_err(|e| e.to_string())?;
  if previous.contains(&created) {
    return Err("Muse 返回了已存在的会话，已停止".to_string());
  }
  let (status, body) = gateway
    .request(session_list_request())
    .await
    .map_err(|e| safe_gateway_status(&e))?;
  if !listed_session_ids(status, &body)
    .map_err(|e| e.to_string())?
    .contains(&created)
  {
    return Err("Muse 会话列表没有确认新会话，已停止".to_string());
  }
  Ok(created)
}

#[cfg(not(target_os = "android"))]
pub(crate) fn safe_gateway_status(error: &GatewayError) -> String {
  match error {
    GatewayError::Http(code) => format!("HTTP {code}"),
    GatewayError::Closed(_) => "closed".to_string(),
    GatewayError::Timeout(_) => "timeout".to_string(),
    GatewayError::Reset(code, _) => format!("reset ({code})"),
    GatewayError::Cancelled => "cancelled".to_string(),
    GatewayError::Ws(_) => "websocket_error".to_string(),
    _ => "protocol_error".to_string(),
  }
}

#[cfg(all(test, not(target_os = "android")))]
mod tests {
  use super::*;
  use crate::send_ledger::{SendError, SendLedger, SendStatus};
  use muse_native_client::chat_send::{Ack, SendAttemptResult};
  use serde_json::json;

  #[test]
  fn receipt_and_timeout_distinguish_confirmed_unsent_and_unknown() {
    let ledger = SendLedger::new();
    let cases = [
      (Ok(Ack { message_id: "receipt".into(), session_id: Some("target".into()), raw: json!({}) }), true, SendStatus::Confirmed),
      (Ok(Ack { message_id: "receipt".into(), session_id: Some("other".into()), raw: json!({}) }), true, SendStatus::Unknown),
      (Err(GatewayError::Timeout("ack")), true, SendStatus::Unknown),
      (Err(GatewayError::Cancelled), false, SendStatus::DefinitivelyFailed),
    ];
    for (index, (outcome, on_wire, expected)) in cases.into_iter().enumerate() {
      let account = format!("fixture-{index}");
      let send_id = ledger.begin_new_muse_conversation(&account, "fixture message").unwrap();
      assert!(matches!(ledger.begin_new_muse_conversation(&account, "fixture message"), Err(SendError::Busy(_))));
      ledger.mark_in_flight_in(&send_id, Some("target")).unwrap();
      let report = finish_send(&ledger, send_id.clone(), None, "target", true, SendAttemptResult {
        on_wire, wrote_frames: 0, outcome,
      });
      let attempt = ledger.attempts().into_iter().find(|attempt| attempt.send_id == send_id).unwrap();
      assert_eq!(attempt.status, expected);
      assert_eq!(report.ok, expected == SendStatus::Confirmed);
      if expected == SendStatus::Unknown {
        assert!(matches!(ledger.begin_new_muse_conversation(&account, "fixture message"), Err(SendError::Unknown(_))));
      }
    }
  }
}
