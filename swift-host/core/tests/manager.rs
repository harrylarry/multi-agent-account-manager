use diehao_manager_core::{read_manager, session_command};
use serde_json::json;
use std::fs;
use uuid::Uuid;

#[test]
fn switches_original_uuids_and_keeps_authentication_scoped() {
    let directory = std::env::temp_dir().join(format!("diehao-switch-{}", Uuid::new_v4()));
    let file = directory.join("accounts.json");
    let m = session_command(&file, json!({"kind":"add", "providerId":"muse", "alias":"Muse A"})).unwrap();
    let h = session_command(&file, json!({"kind":"add", "providerId":"hark", "alias":"Hark A"})).unwrap();
    let m_id = m["spec"]["uuid"].as_str().unwrap();
    let h_id = h["spec"]["uuid"].as_str().unwrap();
    assert_ne!(m_id, h_id);
    assert_eq!(m["spec"]["entryUrl"], "https://muse.ai/");
    assert_eq!(h["spec"]["entryUrl"], "https://app.hark.com/");
    assert!(session_command(&file, json!({"kind":"open", "providerId":"hark", "uuid":m_id})).is_err());
    let before = fs::read(&file).unwrap();
    assert!(session_command(&file, json!({"kind":"commit", "providerId":"muse", "uuid":m_id, "url":"https://app.hark.com/"})).is_err());
    assert_eq!(fs::read(&file).unwrap(), before);
    let command = |kind, provider, uuid, url| session_command(&file, json!({"kind":kind, "providerId":provider, "uuid":uuid, "url":url})).unwrap();
    command("commit", "muse", m_id, "https://muse.ai/");
    command("identityDetected", "muse", m_id, "");
    command("commit", "hark", h_id, "https://app.hark.com/");
    let notice = command("taskReplyDetected", "muse", m_id, "");
    assert_eq!(notice["accounts"][0]["hasUnreadReply"], true);
    assert_eq!(notice["accounts"][1]["hasUnreadReply"], false);
    assert!(notice["accounts"][0]["lastTaskReplyAtMs"].is_u64());
    let reopened = read_manager(&file).unwrap();
    assert_eq!(reopened["accounts"][0]["hasUnreadReply"], true);
    assert_eq!(reopened["accounts"][1]["hasUnreadReply"], false);
    let other = command("identityDetected", "hark", h_id, "");
    assert_eq!(other["accounts"][0]["hasUnreadReply"], true);
    assert_eq!(other["accounts"][1]["hasUnreadReply"], false);
    command("commit", "muse", m_id, "https://muse.ai/");
    let reopened = read_manager(&file).unwrap();
    assert_eq!(reopened["lastCommitted"]["uuid"], m_id);
    assert_eq!(reopened["accounts"][0]["authState"], "authenticated");
    assert_eq!(reopened["accounts"][0]["hasUnreadReply"], false);
    assert_eq!(reopened["accounts"][1]["authState"], "authenticated");
    fs::remove_file(file).unwrap();
    fs::remove_dir(directory).unwrap();
}

#[test]
fn reads_original_account_metadata_without_writes_or_proxy_credentials() {
    let directory = std::env::temp_dir().join(format!("diehao-manager-{}", Uuid::new_v4()));
    fs::create_dir(&directory).unwrap();
    let file = directory.join("accounts.json");
    let account_id = "8915f479-4e7e-42b3-b313-83430010883d";
    let original = json!({
        "version": 2,
        "accounts": [{
            "providerId": "hark", "uuid": account_id, "alias": "测试 Hark",
            "createdAtMs": 1, "group": "测试组", "authState": "authenticated",
            "proxy": {
                "uri": "socks5://proxy.example:1080", "enabled": true,
                "username": "fixture-user", "credentialRef": "fixture-key"
            }
        }],
        "lastCommitted": { "providerId": "hark", "uuid": account_id },
        "pendingCleanup": [], "accountGroups": { "hark": ["原分组"] },
    }).to_string();
    fs::write(&file, &original).unwrap();
    let result = read_manager(&file).unwrap();
    let account = &result["accounts"][0];
    assert_eq!(account["uuid"], account_id);
    assert_eq!(account["alias"], "测试 Hark");
    assert_eq!(account["authState"], "authenticated");
    assert_eq!(account["proxy"], json!({ "enabled": true, "poolEntryId": null }));
    assert_eq!(result["selectedProviderId"], "hark");
    assert_eq!(result["accountGroups"]["hark"], json!(["原分组", "测试组"]));
    let spec = session_command(&file, json!({"kind":"open", "providerId":"hark", "uuid":account_id})).unwrap();
    assert_eq!(spec["uuid"], account_id);
    assert_eq!(spec["proxy"]["scheme"], "socks5");
    assert_eq!(fs::read_to_string(&file).unwrap(), original);
    fs::write(&file, "broken").unwrap();
    assert!(read_manager(&file).is_err());
    assert_eq!(fs::read_to_string(&file).unwrap(), "broken");
    fs::remove_file(&file).unwrap();
    assert_eq!(read_manager(&file).unwrap()["accounts"], json!([]));
    fs::remove_dir(directory).unwrap();
}
