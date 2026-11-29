use serde::Serialize;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct NewConversationResult {
  pub(crate) status: String,
  pub(crate) session_id: Option<String>,
}

#[cfg(any(target_os = "ios", test))]
impl NewConversationResult {
  pub(crate) fn without_session(status: &str) -> Self {
    Self { status: status.to_owned(), session_id: None }
  }

  pub(crate) fn confirmed(session_id: String) -> Self {
    Self { status: "CONFIRMED".into(), session_id: Some(session_id) }
  }
}

#[cfg(target_os = "ios")]
pub(crate) fn muse_result(
  ledger: &crate::send_ledger::SendLedger, outcome: crate::muse_send::SendOutcome,
) -> NewConversationResult {
  if ledger.is_poisoned() { return NewConversationResult::without_session("UNKNOWN"); }
  let session_id = outcome.session_id.filter(|id| outcome.ok && uuid::Uuid::parse_str(id).is_ok());
  NewConversationResult { status: outcome.status, session_id }
}

#[cfg(target_os = "ios")]
pub(crate) use ios::verify_muse;
#[cfg(any(target_os = "ios", test))]
pub(crate) use ios::send_hark;

#[cfg(any(target_os = "ios", test))]
mod ios {
  use super::NewConversationResult as ResultView;
  use crate::{hark_send, hark_sessions::Transport, probe_cancel::CancelToken,
    send_ledger::{SendError, SendKind, SendLedger}};
  #[cfg(target_os = "ios")]
  use {crate::{egress::AccountEgress, muse_sessions}, muse_native_client::cookie::SessionCookies};
  use std::{future::Future, time::Duration};
  #[cfg(target_os = "ios")]
  use uuid::Uuid;

  #[cfg(target_os = "ios")]
  pub(crate) async fn verify_muse(
    ledger: &SendLedger, uuid: &str, text: &str, token: &mut CancelToken,
    credentials: impl Future<Output = Result<(AccountEgress, SessionCookies), String>>,
    budget: Duration,
  ) -> ResultView {
    let unknown = || ResultView::without_session("UNKNOWN");
    let Some(attempt) = ledger.pending_conversation(uuid, text, SendKind::NewMuseConversation) else { return unknown(); };
    let Ok(session) = Uuid::parse_str(&attempt.conversation_id) else { return unknown(); };
    let verified = tokio::select! {
      biased;
      _ = token.cancelled() => false,
      result = tokio::time::timeout(budget, Box::pin(async {
        let (egress, cookies) = credentials.await?;
        if cookies.is_empty() { return Ok(false); }
        muse_sessions::verify_first_message(&egress, &cookies, session, &attempt.digest).await
      })) => result.is_ok_and(|result| result.unwrap_or(false)),
    };
    if !verified { return unknown(); }
    ledger.confirm(&attempt.send_id);
    if ledger.is_poisoned() { return unknown(); }
    ResultView::confirmed(session.to_string())
  }

  pub(crate) async fn send_hark<'a>(
    ledger: &SendLedger, uuid: &str, text: &str, verify: bool, token: &mut CancelToken,
    connection: impl Future<Output = Result<Transport<'a>, String>>,
  ) -> ResultView {
    let no_session = ResultView::without_session;
    let mission = match ledger.mission(uuid) {
      Ok(mission) => mission,
      Err(SendError::Busy(_)) => return no_session("BUSY"),
      Err(_) => return no_session("UNKNOWN"),
    };
    let pending = ledger.pending_conversation(uuid, text, SendKind::HarkMessage);
    if verify != pending.is_some() { return no_session("UNKNOWN"); }
    let transport = tokio::select! {
      biased;
      _ = token.cancelled() => return no_session(if verify { "UNKNOWN" } else { "DEFINITIVELY_FAILED" }),
      connected = connection => match connected {
        Ok(transport) => transport,
        Err(_) => return no_session(if verify { "UNKNOWN" } else { "DEFINITIVELY_FAILED" }),
      },
    };
    if let Some(attempt) = pending {
      let checked = tokio::select! {
        biased;
        _ = token.cancelled() => false,
        response = tokio::time::timeout(Duration::from_secs(25),
          hark_send::verify_product_reply(&transport, &attempt.conversation_id, &attempt.send_id)) => response.unwrap_or(false),
      };
      if !checked { return no_session("UNKNOWN"); }
      ledger.confirm(&attempt.send_id);
      if ledger.is_poisoned() { return no_session("UNKNOWN"); }
      return ResultView::confirmed(attempt.conversation_id);
    }
    match Box::pin(hark_send::send_isolated(&transport, ledger, &mission, text, token,
      Duration::from_secs(24), hark_send::Purpose::Product)).await {
      Ok(report) if report.confirmed => ResultView::confirmed(report.conversation_id),
      Ok(_) => no_session("UNKNOWN"),
      Err(_) if ledger.is_poisoned() || ledger.busy_account(uuid).is_some() => no_session("UNKNOWN"),
      Err(_) => no_session("DEFINITIVELY_FAILED"),
    }
  }
}
