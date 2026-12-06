use crate::{storage, Result};
use serde_json::{Map, Value};
use std::{env, io, path::Path};

fn text(value: Option<&Value>) -> Result<&str> {
    match value {
        None | Some(Value::Null) => Ok(""),
        Some(Value::String(s)) => Ok(s),
        _ => Err("expected a JSON string field"),
    }
}

pub(crate) fn truthy(value: Option<&Value>) -> bool {
    match value {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => !s.is_empty(),
        Some(Value::Array(a)) => !a.is_empty(),
        Some(Value::Object(o)) => !o.is_empty(),
        Some(Value::Number(n)) => n.as_f64() != Some(0.0),
    }
}

fn from_stdin() -> Result<Value> {
    serde_json::from_reader(io::stdin().lock()).map_err(|_| "invalid stdin JSON")
}

fn env_required(name: &str) -> Result<String> {
    env::var(name).map_err(|_| "missing required environment variable")
}

fn base64url_decode(input: &str) -> Option<Vec<u8>> {
    let mut output = Vec::with_capacity(input.len() * 3 / 4);
    let (mut buffer, mut bits) = (0u32, 0u32);
    for byte in input.bytes().take_while(|b| *b != b'=') {
        let digit = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b'-' => 62,
            b'_' => 63,
            _ => return None,
        };
        buffer = (buffer << 6) | u32::from(digit);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            output.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    Some(output)
}

fn jwt_claims(token: &str) -> Value {
    token
        .split('.')
        .nth(1)
        .and_then(base64url_decode)
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .filter(Value::is_object)
        .unwrap_or(Value::Null)
}

fn label(value: Option<&Value>) -> String {
    let joined = value
        .and_then(Value::as_str)
        .unwrap_or("")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    if joined.is_empty() {
        "-".into()
    } else {
        joined
    }
}

// Prints "<identity>\t<email>\t<method>" for an agy (Antigravity CLI) login: the raw
// Keychain value, "go-keyring-base64:<base64 JSON>" or plain JSON. Never prints tokens.
fn agy_identity(raw: &str) -> Result<String> {
    let raw = raw.trim();
    let data: Value = match raw.strip_prefix("go-keyring-base64:") {
        Some(encoded) => {
            let url_safe: String = encoded
                .chars()
                .map(|c| match c {
                    '+' => '-',
                    '/' => '_',
                    '-' | '_' => '!',
                    other => other,
                })
                .collect();
            let bytes = base64url_decode(&url_safe).ok_or("invalid agy login encoding")?;
            serde_json::from_slice(&bytes).map_err(|_| "invalid agy login JSON")?
        }
        None => serde_json::from_str(raw).map_err(|_| "invalid agy login JSON")?,
    };
    let field = |value: &Value, key: &str| {
        value
            .get(key)
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim()
            .to_string()
    };
    let token = data.get("token").cloned().unwrap_or(Value::Null);
    let email = field(&data, "id_token_email");
    let has_token = token.is_object()
        && (!field(&token, "refresh_token").is_empty()
            || !field(&token, "access_token").is_empty());
    if !has_token || email.is_empty() {
        return Err("no usable agy login");
    }
    let method = match field(&data, "auth_method") {
        m if m.is_empty() => "-".to_string(),
        m => m,
    };
    Ok(format!(
        "google:{}\t{}\t{}",
        email.to_lowercase(),
        email,
        method
    ))
}

// Prints "<identity>\t<email>\t<plan>" for a Codex auth.json. Never prints tokens.
fn codex_identity(data: &Value) -> Result<String> {
    if !data.is_object() {
        return Err("expected a Codex auth object");
    }
    let field = |value: &Value, key: &str| {
        value
            .get(key)
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    let tokens = data
        .get("tokens")
        .filter(|t| t.is_object())
        .cloned()
        .unwrap_or(Value::Null);
    let has_tokens = tokens.as_object().is_some_and(|t| !t.is_empty());
    let key = field(data, "OPENAI_API_KEY");
    if !key.is_empty() && (field(data, "auth_mode") == "apikey" || !has_tokens) {
        let chars: Vec<char> = key.chars().collect();
        let tail: String = chars[chars.len().saturating_sub(8)..].iter().collect();
        return Ok(format!("apikey:{tail}\tAPI key\t-"));
    }
    let claims = jwt_claims(&field(&tokens, "id_token"));
    let auth = claims
        .get("https://api.openai.com/auth")
        .cloned()
        .unwrap_or(Value::Null);
    let first = |candidates: [String; 3]| {
        candidates
            .into_iter()
            .find(|v| !v.is_empty())
            .unwrap_or_default()
    };
    let user = first([
        field(&auth, "chatgpt_user_id"),
        field(&auth, "user_id"),
        field(&claims, "sub"),
    ]);
    let account = first([
        field(&auth, "chatgpt_account_id"),
        field(&tokens, "account_id"),
        String::new(),
    ]);
    if user.is_empty() && account.is_empty() {
        return Err("no Codex login found");
    }
    Ok(format!(
        "chatgpt:{user}:{account}\t{}\t{}",
        label(claims.get("email")),
        label(auth.get("chatgpt_plan_type"))
    ))
}

fn provider_settings(run: bool) -> Result<()> {
    // Retain the existing shell environment boundary: secrets never enter argv.
    let prefix = if run { "RELAY_RUN" } else { "RELAY_PROVIDER" };
    let mut object = Map::new();
    for (suffix, provider_key, run_key) in [
        ("BASE_URL", "base_url", "ANTHROPIC_BASE_URL"),
        ("TOKEN", "auth_token", "ANTHROPIC_AUTH_TOKEN"),
        ("MODEL", "model", "ANTHROPIC_MODEL"),
        (
            "SUBAGENT_MODEL",
            "subagent_model",
            "CLAUDE_CODE_SUBAGENT_MODEL",
        ),
    ] {
        let name = format!("{prefix}_{suffix}");
        let required = matches!(suffix, "BASE_URL" | "TOKEN");
        let value = if required {
            env_required(&name)?
        } else {
            env::var(name).unwrap_or_default()
        };
        if required || !value.is_empty() {
            object.insert(
                if run { run_key } else { provider_key }.into(),
                Value::String(value),
            );
        }
    }
    let fast_model = env::var(format!("{prefix}_FAST_MODEL")).unwrap_or_default();
    if !fast_model.is_empty() {
        if run {
            // A non-Anthropic backend: point the opus/sonnet/haiku aliases and
            // background requests at models the gateway actually serves.
            for key in [
                "ANTHROPIC_DEFAULT_HAIKU_MODEL",
                "ANTHROPIC_SMALL_FAST_MODEL",
            ] {
                object.insert(key.into(), Value::String(fast_model.clone()));
            }
            let model = env::var("RELAY_RUN_MODEL").unwrap_or_default();
            if !model.is_empty() {
                for key in [
                    "ANTHROPIC_DEFAULT_OPUS_MODEL",
                    "ANTHROPIC_DEFAULT_SONNET_MODEL",
                ] {
                    object.insert(key.into(), Value::String(model.clone()));
                }
            }
        } else {
            object.insert("fast_model".into(), Value::String(fast_model));
        }
    }
    if env::var(format!("{prefix}_DISCOVER")).unwrap_or_default() == "1" {
        if run {
            object.insert(
                "CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY".into(),
                Value::String("1".into()),
            );
        } else {
            object.insert("discover_models".into(), Value::Bool(true));
        }
    }
    if !run && env::var("RELAY_PROVIDER_AGENT").unwrap_or_default() == "codex" {
        object.insert("agent".into(), Value::String("codex".into()));
    }
    let managed = env::var("RELAY_PROVIDER_MANAGED").unwrap_or_default();
    if !run && !managed.is_empty() {
        object.insert("managed".into(), Value::String(managed));
    }
    let value = if run {
        let mut outer = Map::new();
        outer.insert("env".into(), Value::Object(object));
        Value::Object(outer)
    } else {
        Value::Object(object)
    };
    let path = env_required(if run {
        "RELAY_RUN_SETTINGS_FILE"
    } else {
        "RELAY_PROVIDER_PATH"
    })?;
    storage::write(Path::new(&path), &value)
}

pub fn run(operation: &str, args: &[String]) -> Result<()> {
    match (operation, args) {
        ("provider-field", [path, field]) => {
            let value = storage::read(Path::new(path))?;
            println!("{}", text(value.get(field))?);
        }
        ("provider-discover", [path]) => {
            let value = storage::read(Path::new(path))?;
            println!(
                "{}",
                if truthy(value.get("discover_models")) {
                    "1"
                } else {
                    ""
                }
            );
        }
        ("account-email", [path]) => {
            // Missing or corrupt Claude metadata has always been optional.
            let value = storage::read(Path::new(path)).unwrap_or(Value::Null);
            println!(
                "{}",
                text(value.pointer("/oauthAccount/emailAddress")).unwrap_or("")
            );
        }
        ("codex-identity", [path]) => {
            println!("{}", codex_identity(&storage::read(Path::new(path))?)?);
        }
        ("agy-identity", [path]) => {
            let raw = std::fs::read_to_string(path).map_err(|_| "cannot read agy login")?;
            println!("{}", agy_identity(&raw)?);
        }
        ("read-version", [path]) => {
            let value = storage::read(Path::new(path))?;
            let version = value
                .get("version")
                .and_then(Value::as_str)
                .ok_or("missing version string")?;
            println!("{version}");
        }
        ("access-token", []) => {
            let value = from_stdin()?;
            println!("{}", text(value.pointer("/claudeAiOauth/accessToken"))?);
        }
        ("format-json", []) => {
            let value = from_stdin()?;
            println!(
                "{}",
                serde_json::to_string_pretty(&value).map_err(|_| "cannot encode JSON")?
            );
        }
        ("provider-add", []) => provider_settings(false)?,
        ("run-settings", []) => provider_settings(true)?,
        _ => return Err("invalid operation arguments"),
    }
    Ok(())
}
