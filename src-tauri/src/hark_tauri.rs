use crate::{hark_native::{run_probe, HarkProbe, HarkRecovery}, hark_sessions::Transport};

pub async fn diagnose(
  app: &tauri::AppHandle,
  uuid: &str,
  setting: Option<&crate::storage::ProxySetting>,
  timezone: &str,
) -> HarkProbe {
  read_account(app, uuid, setting, timezone, false).await
}

pub async fn recover(
  app: &tauri::AppHandle, uuid: &str, setting: Option<&crate::storage::ProxySetting>, timezone: &str,
) -> HarkRecovery {
  let probe = Box::pin(read_account(app, uuid, setting, timezone, true)).await;
  probe.into_recovery()
}

pub(crate) async fn account_http(
  app: &tauri::AppHandle,
  uuid: &str,
  setting: Option<&crate::storage::ProxySetting>,
) -> Result<(reqwest::Client, reqwest::header::HeaderValue), String> {
  use muse_native_client::cookie::{SessionCookie, SessionCookies};
  use reqwest::header::HeaderValue;
  use std::time::Duration;
  use zeroize::Zeroizing;

    let egress = crate::resolve_account_egress(app, setting)?;
    let client = egress
      .http_client_no_retry(Duration::from_secs(18))
      .map_err(|e| e.to_string())?;
    let cookies = tokio::time::timeout(
      Duration::from_secs(10),
      tauri_plugin_account_session::get_hark_api_cookies(app, uuid),
    )
    .await
    .map_err(|_| "Hark 登录态读取超时".to_string())?
    .map_err(|_| "无法读取 Hark 登录态".to_string())?;
    let cookies = SessionCookies {
      cookies: cookies
        .into_iter()
        .map(|c| SessionCookie {
          name: c.name,
          value: c.value,
        })
        .collect(),
    };
    if cookies.is_empty() {
      return Err("请在 Spike 中登录非主力 Hark 账号".to_string());
    }
    let cookie = Zeroizing::new(cookies.cookie_header());
    let mut header =
      HeaderValue::from_str(&cookie).map_err(|_| "Hark 登录态格式无效".to_string())?;
    header.set_sensitive(true);
    Ok((client, header))
}

async fn read_account(
  app: &tauri::AppHandle, uuid: &str, setting: Option<&crate::storage::ProxySetting>,
  timezone: &str, collect_replies: bool,
) -> HarkProbe {
  match account_http(app, uuid, setting).await {
    Ok((client, header)) => run_probe(client, header, timezone, "https://app.hark.com", collect_replies).await,
    Err(error) => HarkProbe::from_error(error),
  }
}

pub(crate) async fn fetch_unread_total(
  app: &tauri::AppHandle, uuid: &str, setting: Option<&crate::storage::ProxySetting>, timezone: &str,
) -> Result<Option<u64>, String> {
  let (client, cookie) = account_http(app, uuid, setting).await?;
  let transport = Transport { client, cookie, timezone, origin: "https://app.hark.com" };
  crate::hark_sessions::fetch_unread_total(&transport).await
}
