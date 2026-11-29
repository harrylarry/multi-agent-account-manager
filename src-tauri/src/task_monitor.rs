use crate::{providers::ProviderId, storage::AccountRecord};
use muse_native_client::approvals::ApprovalItem;
use serde_json::Value;

pub(crate) fn tier(value: Option<&str>) -> Result<(&'static str, u64), String> {
  match value.unwrap_or("watch") {
    "live" => Ok(("live", 18)),
    "watch" => Ok(("watch", 5)),
    "idle" => Ok(("idle", 2)),
    _ => Err("任务监听档位无效".into()),
  }
}

#[cfg(target_os = "ios")]
pub(crate) fn muse_result(probe: Result<crate::muse_watch::WatchProbe, String>) -> (Option<&'static str>, Vec<String>) {
  probe.ok().filter(|probe| probe.status.is_some_and(|status| (200..300).contains(&status)))
    .map_or((None, Vec::new()), |probe| (probe.ok.then_some(probe.summary.activity).flatten(), probe.completed_ids))
}

pub(crate) fn pending(items: Vec<ApprovalItem>, now: i64) -> Vec<ApprovalItem> {
  items.into_iter().filter(|item| item.status == "pending" && (item.expires_at_ms == 0 || item.expires_at_ms > now)).collect()
}

pub(crate) fn apply(
  account: &mut AccountRecord, is_active: bool, completed: &[String], pending: Option<&[ApprovalItem]>, now: u64,
) -> Vec<(&'static str, String, Option<Value>)> {
  let mut notices = Vec::new();
  for (kind, id) in completed.iter().map(|id| ("complete", id.as_str()))
    .chain(pending.into_iter().flatten().map(|item| ("approval", item.id.as_str())))
  {
    let digest = ring::digest::digest(&ring::digest::SHA256, format!("{}|{kind}|{id}", account.uuid).as_bytes());
    let key: String = digest.as_ref().iter().map(|byte| format!("{byte:02x}")).collect();
    if account.task_notice_keys.contains(&key) { continue; }
    if account.task_notice_keys.len() >= 256 {
      account.task_notice_keys.drain(..account.task_notice_keys.len() - 255);
    }
    account.task_notice_keys.push(key.clone());
    if kind == "complete" && !is_active {
      account.has_unread_reply = true;
      account.last_task_reply_at_ms = Some(now);
    }
    if account.task_notifications {
      let action = pending.into_iter().flatten().find(|item| account.provider_id == ProviderId::Muse && kind == "approval"
        && item.id == id && item.status == "pending" && item.expires_at_ms > now as i64
        && !item.session_scope_id.is_empty()).and_then(|item| {
        let allow = item.choices.iter().any(|choice| choice.decision == "allow_once" && choice.scope.is_none());
        let deny = item.choices.iter().any(|choice| choice.decision == "deny" && choice.scope.is_none());
        (allow || deny).then(|| serde_json::json!({"uuid":account.uuid, "approvalId":item.id,
          "sessionScopeId":item.session_scope_id, "expiresAtMs":item.expires_at_ms, "allow":allow, "deny":deny}))
      });
      notices.push((kind, key, action));
    }
  }
  if let Some(items) = pending { account.pending_approval_count = Some(items.len()); }
  notices
}


#[cfg(test)]
mod tests {
  use super::*;
  use serde_json::json;
  use uuid::Uuid;

  #[test]
  fn notices_are_account_scoped_deduplicated_and_offer_only_current_shortcuts() {
    let account_id = Uuid::new_v4().to_string();
    let mut account: AccountRecord = serde_json::from_value(json!({
      "providerId":"muse", "uuid":account_id, "alias":"Fixture", "createdAtMs":1,
      "authState":"authenticated", "taskNotifications":true,
    })).unwrap();
    let approval = |id, expiry, choices| serde_json::from_value(json!({
      "id":id, "kind":"tool", "displayName":"Fixture", "requestedAtMs":1,
      "expiresAtMs":expiry, "status":"pending", "sessionScopeId":"scope", "choices":choices,
    })).unwrap();
    let items = pending(vec![
      approval("current", 20, json!([{"decision":"allow_once"},{"decision":"allow_always","scope":"entity"}])),
      approval("expired", 3, json!([{"decision":"deny"}])),
      approval("missing-expiry", 0, json!([{"decision":"deny"}])),
    ], 10);
    assert_eq!(tier(Some("live")).unwrap(), ("live", 18));
    assert!(tier(Some("invalid")).is_err());
    let completed = vec!["result".to_owned()];
    let notices = apply(&mut account, false, &completed, Some(&items), 10);
    assert_eq!(account.pending_approval_count, Some(2));
    assert!(account.has_unread_reply);
    assert_eq!(account.last_task_reply_at_ms, Some(10));
    assert_eq!(notices.len(), 3);
    let allowed = notices[1].2.as_ref().unwrap();
    assert_eq!(allowed["uuid"], account_id);
    assert_eq!(allowed["allow"], true);
    assert_eq!(allowed["deny"], false);
    assert!(notices[2].2.is_none());
    account.has_unread_reply = false;
    assert!(apply(&mut account, false, &completed, Some(&items), 11).is_empty());
    assert!(!account.has_unread_reply);
    let mut hark = account.clone();
    hark.uuid = Uuid::new_v4().to_string();
    hark.provider_id = ProviderId::Hark;
    assert_eq!(apply(&mut hark, true, &completed, None, 12).len(), 1);
    assert!(!hark.has_unread_reply);
  }
}
