use crate::{account_cookies, egress::AccountEgress, load_store, providers, proxy_pool::{self, ApplyEntry, ProxyPool}, secrets::Secrets, session, storage};
use serde_json::{json, Value};
use std::{path::Path, time::Duration};
use storage::{AccountsStoreFile, ProxySetting};
use uuid::Uuid;
use zeroize::Zeroizing;

static POOL_WRITE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn secrets(path: &Path) -> Result<Secrets, String> {
    Ok(Secrets::new(path.parent().ok_or("无法定位凭据目录")?))
}

fn id(request: &Value, key: &str) -> Result<Option<Uuid>, String> {
    if request[key].is_null() { return Ok(None); }
    request[key].as_str().and_then(|raw| Uuid::parse_str(raw).ok()).map(Some).ok_or("代理标识无效".into())
}

fn select(pool: &ProxyPool, store: &AccountsStoreFile, id: Uuid) -> Result<ApplyEntry, String> {
    pool.selected(id).or_else(|original| {
        let entry = store.restored_proxy_pool.iter().find(|entry| proxy_pool::restored_entry_id(entry) == id).ok_or(original)?;
        if entry.requires_auth { return Err("导入完整的代理认证信息后才能使用".into()); }
        Ok(ApplyEntry { endpoint: entry.endpoint.clone(), username: None, password: None })
    })
}

pub fn new_proxy(path: &Path, store: &AccountsStoreFile, uuid: &str, pool_id: Uuid)
    -> Result<(ProxySetting, Option<Zeroizing<String>>), String> {
    if store.accounts.iter().any(|account| account.uuid != uuid &&
        account.proxy.as_ref().is_some_and(|proxy| proxy.pool_entry_id == Some(pool_id))) {
        return Err("该池条目已绑定另一个账号，请选择其他代理".into());
    }
    let entry = select(&ProxyPool::read(&secrets(path)?)?, store, pool_id)?;
    let request = json!({ "uri": entry.endpoint, "username": entry.username, "password": entry.password, "enabled": true });
    proxy_setting(&request, uuid, Some(pool_id))
}

type StagedProxy = (ProxySetting, Option<Zeroizing<String>>);

pub fn add_proxy(path: &Path, store: &AccountsStoreFile, request: &Value, uuid: &str) -> Result<Option<StagedProxy>, String> {
    id(request, "proxyEntryId")?.map(|id| new_proxy(path, store, uuid, id)).transpose()
}

pub fn stage_add_secret(path: &Path, route: Option<&StagedProxy>) -> Result<Option<(Secrets, String)>, String> {
    let Some((setting, Some(password))) = route else { return Ok(None); };
    let reference = setting.credential_ref.as_deref().ok_or("缺少代理凭据标识")?;
    let keychain = secrets(path)?;
    keychain.set(reference, password)?;
    Ok(Some((keychain, reference.to_owned())))
}

fn proxy_setting(request: &Value, uuid: &str, pool_id: Option<Uuid>)
    -> Result<(ProxySetting, Option<Zeroizing<String>>), String> {
    let uri = request["uri"].as_str().ok_or("请输入代理")?.trim();
    let parsed = muse_native_client::proxy::ProxyConfig::parse_endpoint(uri).map_err(|error| error.to_string())?;
    let userinfo = uri.split_once("://").and_then(|(_, tail)| tail.split('/').next())
        .and_then(|authority| authority.rsplit_once('@').map(|(ui, _)| ui));
    if userinfo.is_some_and(|ui| ui.contains(':')) {
        return Err("代理 URI 不得包含明文密码；请用独立字段提交并由 Keychain 保存".into());
    }
    let username = request["username"].as_str().map(str::trim).filter(|name| !name.is_empty()).map(str::to_owned);
    let has_user = username.is_some() || parsed.username.as_ref().is_some_and(|name| !name.is_empty());
    let password = request["password"].as_str().filter(|value| !value.is_empty()).map(|value| Zeroizing::new(value.to_owned()));
    let setting = ProxySetting {
        pool_entry_id: pool_id, uri: uri.into(), username,
        credential_ref: has_user.then(|| format!("proxy-{uuid}")),
        enabled: request["enabled"].as_bool().ok_or("无效的代理开关")?,
    };
    setting.validate()?;
    if has_user && password.is_none() { return Err("启用了代理认证，但没有提供代理密码".into()); }
    Ok((setting, password))
}

pub fn proxy_view(setting: &ProxySetting, secrets: &Secrets) -> Value {
    let available = setting.credential_ref.as_deref().map(|reference| {
        matches!(secrets.get(reference), Ok(Some(secret)) if !secret.is_empty())
    });
    json!({ "poolEntryId": setting.pool_entry_id, "enabled": setting.enabled, "display": setting.display_safe(),
        "scheme": muse_native_client::proxy::ProxyConfig::parse_endpoint(&setting.uri).ok().map(|uri| uri.scheme),
        "hasCredentials": setting.credential_ref.is_some(), "credentialAvailable": available, "webview": null })
}

pub fn proxy_change(path: &Path, store: &mut AccountsStoreFile, request: &Value) -> Result<Value, String> {
    let index = session::checked_account(store, request)?;
    let uuid = store.accounts[index].uuid.clone();
    let old_reference = store.accounts[index].proxy.as_ref().and_then(|setting| setting.credential_ref.clone());
    let (setting, password) = match request["kind"].as_str() {
        Some("apply_pool") => {
            let pool_id = id(request, "entryId")?.ok_or("缺少代理标识")?;
            let (setting, password) = new_proxy(path, store, &uuid, pool_id)?;
            (Some(setting), password)
        }
        Some("set_proxy") => {
            let (setting, password) = proxy_setting(request, &uuid, None)?;
            (Some(setting), password)
        }
        _ => (None, None),
    };
    if request["validateOnly"] == true { return Ok(json!({})); }
    let reference = setting.as_ref().and_then(|setting| setting.credential_ref.as_deref());
    let keychain = secrets(path)?;
    let staged = match (reference, &password) {
        (Some(reference), Some(password)) => {
            let previous = keychain.get(reference)?;
            keychain.set(reference, password)?;
            Some((reference, previous))
        }
        _ => None,
    };
    store.accounts[index].proxy = setting.clone();
    if let Err(error) = session::write_store(path, store) {
        if let Some((key, previous)) = staged {
            let restored = match previous {
                Some(previous) => keychain.set(key, &previous),
                None => keychain.delete(key),
            };
            if restored.is_err() { return Err("代理配置写入失败，旧凭据无法恢复，账号出口保持隔离".into()); }
        }
        return Err(error);
    }
    let default_reference = format!("proxy-{uuid}");
    if reference.is_none() {
        keychain.delete(&default_reference)?;
    }
    if let Some(old) = old_reference.as_deref().filter(|old| Some(*old) != reference && *old != default_reference.as_str()) {
        keychain.delete(old)?;
    }
    let config = session::session_spec(&store.accounts[index])?;
    Ok(json!({ "view": setting.as_ref().map(|setting| proxy_view(setting, &keychain)), "config": config["proxy"] }))
}

pub fn cookie_request(request: &Value) -> Result<Value, String> {
    let provider = request["providerId"].as_str().and_then(providers::ProviderId::parse).ok_or("服务标识无效")?;
    let now = storage::now_ms() as f64 / 1000.0;
    match request["kind"].as_str() {
        Some("prepare_cookie_export") => {
            let raw = request["raw"].as_str().ok_or("无法读取 Cookie 导出数据")?;
            let entries = serde_json::from_str(raw).map_err(|_| "无法读取 Cookie 导出格式")?;
            let (text, count, skipped) = account_cookies::prepare_export(entries, provider.as_str(), now)?;
            Ok(json!({ "clipboardText": text.as_str(), "count": count, "skipped": skipped }))
        }
        _ => {
            let raw = request["raw"].as_str().ok_or("请输入 Cookie")?;
            let cookies = account_cookies::parse(raw, provider.as_str(), now)?;
            if request["kind"] == "parse_cookies" { return Ok(json!({ "cookies": cookies })); }
            let domains = cookies.iter().map(|cookie| cookie.domain.trim_start_matches('.'))
                .collect::<std::collections::BTreeSet<_>>();
            let expiry = cookies.iter().filter_map(|cookie| cookie.expiration_date).min_by(f64::total_cmp);
            Ok(json!({ "count": cookies.len(), "domains": domains, "nextExpiry": expiry }))
        }
    }
}

pub fn read_proxy(path: &Path, store: &AccountsStoreFile, request: &Value) -> Result<Value, String> {
    let account = &store.accounts[session::checked_account(store, request)?];
    let keychain = secrets(path)?;
    Ok(json!({ "view": account.proxy.as_ref().map(|setting| proxy_view(setting, &keychain)) }))
}

pub fn permits_cookie_profile(store: &AccountsStoreFile, request: &Value) -> Result<Value, String> {
    let account = &store.accounts[session::checked_account(store, request)?];
    Ok(json!({ "uuid": account.uuid }))
}

pub fn query(path: &Path, request: &Value, cancelled: impl Fn() -> bool) -> Result<Value, String> {
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()
        .map_err(|_| "代理网络服务不可用")?;
    runtime.block_on(async {
        let wait_for_cancel = async {
            while !cancelled() { tokio::time::sleep(Duration::from_millis(50)).await; }
        };
        tokio::select! {
            biased;
            _ = wait_for_cancel => Err("代理操作已停止".into()),
            result = Box::pin(proxy_query(path, request)) => result,
        }
    })
}

async fn proxy_query(path: &Path, request: &Value) -> Result<Value, String> {
    let kind = request["kind"].as_str().ok_or("未知代理池操作")?;
    let keychain = secrets(path)?;
    let store = load_store(path).map_err(|_| "无法读取原版账号资料。")?;
    if kind == "measure_account" {
        let account = &store.accounts[session::checked_account(&store, request)?];
        let setting = account.proxy.as_ref().filter(|setting| setting.enabled).ok_or("该账号尚未启用代理")?;
        let egress = AccountEgress::resolve(Some(setting), &keychain)
            .map_err(|_| "账号代理配置或凭据不可用，已阻止直连")?;
        return measure(egress, account.provider_id, false).await;
    }
    let entry_id = id(request, "entryId")?;
    let _pool_write = POOL_WRITE.lock().await;
    let mut pool = ProxyPool::read(&keychain)?;
    if matches!(kind, "measure_entry" | "pool_credentials") {
        let entry_id = entry_id.ok_or("缺少代理标识")?;
        let entry = select(&pool, &store, entry_id)?;
        if kind == "pool_credentials" {
            if request["copy"] == true {
                let text = pool.copy_uri(entry_id).unwrap_or_else(|| Zeroizing::new(entry.endpoint));
                return Ok(json!({ "clipboardText": text.as_str() }));
            }
            return Ok(json!({ "username": entry.username, "password": entry.password }));
        }
        let provider = request["providerId"].as_str().and_then(providers::ProviderId::parse).ok_or("服务标识无效")?;
        let password = entry.password.map(Zeroizing::new);
        let route = AccountEgress::explicit_proxy(&entry.endpoint, entry.username.as_deref(), password.as_ref().map(|secret| secret.as_str()))
            .map_err(|_| "代理格式或认证信息无效")?;
        drop(_pool_write);
        return measure(route, provider, request["inspectExit"] == true).await;
    }
    let action = request["action"].as_str().ok_or("未知代理池操作")?;
    let input = request["input"].as_str().unwrap_or_default();
    let mut restored = store.restored_proxy_pool;
    let before: Vec<_> = store.accounts.iter()
        .filter_map(|account| account.proxy.as_ref()?.pool_entry_id)
        .filter(|id| pool.contains(*id)).collect();
    match action {
        "list" => {}
        "import" => { pool.import(input)?; pool.save(&keychain)?; }
        "edit" => { pool.edit_details(entry_id.ok_or("缺少代理标识")?, input)?; pool.save(&keychain)?; }
        "subscribe" => { pool.subscribe(input.to_owned()).await?; pool.save(&keychain)?; }
        "refresh" => { if pool.refresh(entry_id).await? { pool.save(&keychain)?; } }
        "remove" => {
            let entry_id = entry_id.ok_or("缺少代理标识")?;
            if restored.iter().any(|entry| proxy_pool::restored_entry_id(entry) == entry_id) {
                session::session_command(path, json!({ "kind": "remove_restored_proxy", "entryId": entry_id }))?;
                restored.retain(|entry| proxy_pool::restored_entry_id(entry) != entry_id);
            } else {
                pool.remove(entry_id);
                pool.save(&keychain)?;
            }
        }
        _ => return Err("未知代理池操作".into()),
    }
    let mut view = pool.view()?;
    ProxyPool::push_restored(&mut view, &restored);
    let missing = before.into_iter().filter(|id| !pool.contains(*id)).count();
    Ok(json!({ "view": view, "missing": missing }))
}

async fn measure(route: AccountEgress, provider: providers::ProviderId, inspect: bool) -> Result<Value, String> {
    let client = route.http_client(Duration::from_secs(15), false).map_err(|_| "无法初始化代理测速")?;
    proxy_pool::measure(&client, providers::get_provider(provider).info.entry_url, inspect).await
}

pub fn remove_restored(path: &Path, store: &mut AccountsStoreFile, request: &Value) -> Result<Value, String> {
    let id = id(request, "entryId")?.ok_or("缺少代理标识")?;
    store.restored_proxy_pool.retain(|entry| proxy_pool::restored_entry_id(entry) != id);
    session::write_store(path, store)?;
    Ok(json!({}))
}
