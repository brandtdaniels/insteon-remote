//! The little HTTP the page speaks: one request, one answer, then the connection closes.

use anyhow::{Context, Result, ensure};

/// Writes a request. Refuses a value that could end a header line early.
pub fn request(method: &str, path: &str, token: &str, key: &str, body: &str) -> Result<String> {
    for value in [method, path, token, key] {
        ensure!(
            value.bytes().all(|b| b.is_ascii_graphic()),
            "a request value holds a space or a control character"
        );
    }
    let mut text = format!(
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nX-Insteon-Request: 1\r\n"
    );
    if !token.is_empty() {
        text += &format!("Authorization: Bearer {token}\r\n");
    }
    if !key.is_empty() {
        text += &format!("Idempotency-Key: {key}\r\n");
    }
    if !body.is_empty() {
        text += "Content-Type: application/json\r\n";
    }
    text += &format!("Content-Length: {}\r\n\r\n{body}", body.len());
    Ok(text)
}

/// Reads an answer into `{"status":..,"replayed":..,"body":".."}`.
pub fn answer(bytes: &[u8]) -> Result<String> {
    let text = std::str::from_utf8(bytes).context("the answer wasn't text")?;
    let (head, body) = text
        .split_once("\r\n\r\n")
        .context("the answer wasn't HTTP")?;
    let mut lines = head.lines();
    let status: u16 = lines
        .next()
        .and_then(|l| l.split(' ').nth(1))
        .and_then(|s| s.parse().ok())
        .context("no HTTP status")?;
    let header = |name: &str| {
        head.lines()
            .skip(1)
            .filter_map(|l| l.split_once(':'))
            .find(|(n, _)| n.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.trim())
    };
    ensure!(
        header("Transfer-Encoding").is_none(),
        "the answer was chunked, which this page doesn't read"
    );
    if let Some(length) = header("Content-Length") {
        ensure!(length.parse() == Ok(body.len()), "the answer was cut short");
    }
    let replayed = header("Idempotent-Replay") == Some("true");
    Ok(serde_json::json!({ "status": status, "replayed": replayed, "body": body }).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_command_carries_its_token_key_marker_and_length() {
        let text = request(
            "POST",
            "/api/v1/devices/1A.2B.3C/commands",
            "id.secret",
            "k1",
            "{\"action\":\"on\"}",
        )
        .unwrap();
        for line in [
            "Authorization: Bearer id.secret",
            "Idempotency-Key: k1",
            "X-Insteon-Request: 1",
            "Content-Length: 15",
        ] {
            assert!(text.contains(&format!("\r\n{line}\r\n")), "{line}");
        }
        assert!(text.ends_with("\r\n\r\n{\"action\":\"on\"}"));
    }

    #[test]
    fn a_request_with_no_token_has_no_credential() {
        assert!(
            !request("GET", "/", "", "", "")
                .unwrap()
                .contains("Authorization")
        );
    }

    #[test]
    fn a_value_that_could_add_a_header_is_refused() {
        assert!(request("GET", "/", "a\r\nX: y", "", "").is_err());
    }

    #[test]
    fn an_answer_keeps_a_refusals_status_and_body() {
        let text = answer(
            b"HTTP/1.1 403 Forbidden\r\ncontent-length: 2\r\nidempotent-replay: true\r\n\r\n{}",
        )
        .unwrap();
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(
            (
                value["status"].as_u64(),
                value["replayed"].as_bool(),
                value["body"].as_str()
            ),
            (Some(403), Some(true), Some("{}"))
        );
    }

    #[test]
    fn an_answer_cut_short_is_refused() {
        assert!(answer(b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{}").is_err());
    }
}
