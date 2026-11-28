use reqwest::{header::{HeaderValue, ACCEPT, COOKIE, ORIGIN, REFERER}, Client, Method, RequestBuilder};
use serde::Serialize;
use serde_json::Value;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HarkSessionSummary {
  pub(crate) id: String,
  pub(crate) title: String,
  pub(crate) updated_at_ms: Option<u64>,
  pub(crate) pinned: bool,
  pub(crate) archived: bool,
}

pub(crate) struct Transport<'a> {
  pub client: Client,
  pub cookie: HeaderValue,
  pub timezone: &'a str,
  pub origin: &'a str,
}

impl Transport<'_> {
  pub(crate) fn request(&self, method: Method, path: &str, query: &[(&str, &str)]) -> Result<RequestBuilder, String> {
    let mut url = url::Url::parse(&format!("{}/api{path}", self.origin)).map_err(|_| "Hark 端点无效")?;
    if !query.is_empty() { url.query_pairs_mut().extend_pairs(query); }
    Ok(self.client.request(method, url)
      .header(COOKIE, self.cookie.clone()).header(ACCEPT, "application/json")
      .header(ORIGIN, self.origin).header(REFERER, format!("{}/", self.origin))
      .header("X-Hark-Timezone", self.timezone))
  }

  pub(crate) async fn read(&self, req: RequestBuilder) -> Result<Value, String> {
    checked_json(req.send().await.map_err(|e| crate::egress::safe_http_error("Hark 隔离会话", &e))?).await
  }

  pub(crate) async fn projects(&self) -> Result<Value, String> {
    self.read(self.request(Method::GET, "/conversations", &[])?).await
  }
}

pub(crate) fn valid_project_id(id: &str) -> bool {
  !id.is_empty() && id.len() <= 128 && id.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"_-".contains(&byte))
}

pub(crate) fn project_id(value: &Value) -> Option<&str> {
  value["conversationId"].as_str().or_else(|| value["conversation_id"].as_str())
    .or_else(|| value["conversation"]["id"].as_str()).or_else(|| value["id"].as_str())
    .filter(|id| valid_project_id(id))
}

pub(crate) fn projects(list: &Value) -> Result<&[Value], String> {
  list.as_array().or_else(|| list["conversations"].as_array()).map(Vec::as_slice)
    .ok_or("Hark 会话列表格式无法核验".into())
}

pub(crate) async fn list_projects(transport: &Transport<'_>) -> Result<Vec<HarkSessionSummary>, String> {
  let response = transport.projects().await?;
  let rows = projects(&response)?;
  let mut result = Vec::new();
  for row in rows {
    let Some(id) = project_id(row) else { return Err("Hark 会话列表含无法核验的标识".into()); };
    let conversation = row.get("conversation").unwrap_or(row);
    let title = conversation["title"].as_str().filter(|title| !title.trim().is_empty()).unwrap_or("未命名会话");
    let updated_at_ms = ["updatedAtMs", "updated_at_ms"].iter()
      .find_map(|key| conversation[*key].as_u64()).filter(|time| *time <= 8_640_000_000_000_000);
    result.push(HarkSessionSummary {
      id: id.to_owned(), title: title.chars().take(500).collect(), updated_at_ms,
      pinned: conversation["pinned"] == true, archived: conversation["archived"] == true,
    });
  }
  Ok(result)
}

pub(crate) async fn project_is_main(transport: &Transport<'_>, id: &str) -> Result<bool, String> {
  if !valid_project_id(id) { return Err("Hark 项目标识无效".into()); }
  let main = transport.read(transport.request(Method::GET, "/conversations/main", &[("timezone", transport.timezone)])?).await?;
  let main_id = project_id(&main).or_else(|| main["main"]["id"].as_str()).ok_or("Hark 主会话不可核验")?;
  if main_id == id { return Ok(true); }
  let list = transport.projects().await?;
  if projects(&list)?.iter().any(|row| project_id(row) == Some(id)) { Ok(false) }
  else { Err("该会话不在所选账号的项目列表中".into()) }
}

#[cfg(any(target_os = "ios", test))]
#[cfg(target_os = "ios")]
pub(crate) async fn fetch_unread_total(transport: &Transport<'_>) -> Result<Option<u64>, String> {
  let response = transport.request(Method::GET, "/conversations/unread-count", &[])?.send().await
    .map_err(|error| crate::egress::safe_http_error("Hark 未读查询", &error))?;
  Ok(crate::muse_sessions::parse_unread_total(&checked_json(response).await?))
}

pub(crate) async fn checked_json(mut response: reqwest::Response) -> Result<serde_json::Value, String> {
  if !response.status().is_success() {
    return Err(format!("Hark HTTP {}", response.status().as_u16()));
  }
  let mut body = Vec::new();
  while let Some(bytes) = response
    .chunk()
    .await
    .map_err(|e| crate::egress::safe_http_error("读取 Hark 响应", &e))?
  {
    if body.len().saturating_add(bytes.len()) > 4 * 1024 * 1024 {
      return Err("Hark 响应超出诊断容量".to_string());
    }
    body.extend(bytes);
  }
  serde_json::from_slice(&body).map_err(|_| "Hark JSON 响应无法解析".to_string())
}
