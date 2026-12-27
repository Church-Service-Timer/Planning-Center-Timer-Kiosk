//! Requests to Planning Center, to GitHub for new versions, and the reports in
//! docs/REPORTS.md. Nothing else.
use super::identity;
use serde_json::{Value, json};
use std::{
    sync::{Arc, OnceLock},
    time::Duration,
};
use ureq::{
    Agent,
    tls::{RootCerts, TlsConfig},
};

const PLANNING_CENTER: &str = "https://api.planningcenteronline.com/";
const LIMIT: u64 = 4_000_000;

pub struct Client {
    agent: Agent,
    releases: String,
    reports: OnceLock<String>,
}

/// TLS that starts with the post-quantum key exchange and still accepts the
/// classical ones.
fn agent(roots: RootCerts) -> Agent {
    Agent::config_builder()
        .https_only(true)
        .http_status_as_error(false)
        .max_redirects(0)
        .max_redirects_will_error(false)
        .proxy(None)
        .timeout_global(Some(Duration::from_secs(20)))
        .tls_config(TlsConfig::builder().root_certs(roots).unversioned_rustls_crypto_provider(Arc::new(identity::provider())).build())
        .build()
        .new_agent()
}

fn plain(url: &str) -> bool {
    url.bytes().all(|byte| byte.is_ascii_graphic()) && !url.contains(['#', '\\', '@'])
}

impl Client {
    pub fn new(update_repo: &str) -> Self {
        Self { agent: agent(RootCerts::PlatformVerifier), releases: format!("https://api.github.com/repos/{update_repo}/releases"), reports: OnceLock::new() }
    }

    /// The bundle names this address once, while it starts.
    pub fn allow_reports(&self, url: &str) -> Result<(), &'static str> {
        if !url.starts_with("https://") || !plain(url) {
            return Err("This address is not allowed.");
        }
        self.reports.set(url.into()).map_err(|_| "The address for reports is already set.")
    }

    fn allowed(&self, method: &str, url: &str) -> bool {
        if !plain(url) {
            return false;
        }
        (method == "POST" && self.reports.get().is_some_and(|reports| reports == url))
            || (url.starts_with(PLANNING_CENTER) && matches!(method, "GET" | "POST"))
            || (method == "GET" && (url == format!("{}/latest", self.releases) || url == format!("{}?per_page=20", self.releases)))
    }

    /// An error never says more than that the request failed: the text could
    /// hold an address or a code.
    pub fn send(&self, args: &Value) -> Result<Value, &'static str> {
        const FAILED: &str = "The request failed.";
        let method = args["method"].as_str().unwrap_or("GET");
        let url = args["url"].as_str().unwrap_or_default();
        if !self.allowed(method, url) {
            return Err("This address is not allowed.");
        }
        let headers: Vec<_> = args["headers"].as_object().into_iter().flatten().filter_map(|(name, value)| Some((name, value.as_str()?))).collect();
        let response = if method == "POST" {
            let request = headers.iter().fold(self.agent.post(url), |request, (name, value)| request.header(name.as_str(), *value));
            request.send(args["body"].as_str().unwrap_or_default())
        } else {
            let request = headers.iter().fold(self.agent.get(url), |request, (name, value)| request.header(name.as_str(), *value));
            request.call()
        };
        let mut response = response.map_err(|_| FAILED)?;
        let status = response.status().as_u16();
        let retry = response.headers().get("retry-after").and_then(|value| value.to_str().ok()).map(str::to_owned);
        let body = response.body_mut().with_config().limit(LIMIT).read_to_vec().map_err(|_| FAILED)?;
        let body = String::from_utf8(body).map_err(|_| FAILED)?;
        Ok(json!({ "status": status, "body": body, "headers": { "retry-after": retry } }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustls::{NamedGroup, pki_types::PrivateKeyDer};
    use std::{
        io::{Read, Write},
        net::TcpListener,
        thread,
    };

    #[test]
    fn only_planning_center_and_our_releases() {
        let client = Client::new("example/kiosk");
        for (method, url) in [
            ("GET", "https://api.planningcenteronline.com/services/v2/folders?per_page=100"),
            ("POST", "https://api.planningcenteronline.com/oauth/token"),
            ("GET", "https://api.github.com/repos/example/kiosk/releases/latest"),
            ("GET", "https://api.github.com/repos/example/kiosk/releases?per_page=20"),
        ] {
            assert!(client.allowed(method, url), "{url}");
        }
        for (method, url) in [
            ("GET", "http://api.planningcenteronline.com/services/v2"),
            ("GET", "https://api.planningcenteronline.com.example.com/"),
            ("GET", "https://api.planningcenteronline.com:444/"),
            ("GET", "https://api.planningcenteronline.com@example.com/"),
            ("GET", "https://api.planningcenteronline.com/a#b"),
            ("GET", "https://api.planningcenteronline.com/a\r\nHost: x"),
            ("DELETE", "https://api.planningcenteronline.com/services/v2"),
            ("GET", "https://api.github.com/repos/example/other/releases/latest"),
            ("POST", "https://api.github.com/repos/example/kiosk/releases/latest"),
            ("GET", "file:///etc/passwd"),
        ] {
            assert!(!client.allowed(method, url), "{url}");
            assert!(client.send(&json!({ "method": method, "url": url })).is_err());
        }
    }

    #[test]
    fn reports_go_to_one_address_that_is_set_once() {
        let client = Client::new("example/kiosk");
        let url = "https://reports.example.com/v1";
        assert!(!client.allowed("POST", url));
        assert!(client.allow_reports("http://reports.example.com/v1").is_err());
        assert!(client.allow_reports("https://someone@example.com/v1").is_err());
        client.allow_reports(url).unwrap();
        assert!(client.allowed("POST", url));
        assert!(!client.allowed("GET", url));
        assert!(!client.allowed("POST", "https://reports.example.com/v1/other"));
        assert!(client.allow_reports("https://example.com/").is_err());
        assert!(!client.allowed("POST", "https://example.com/"));
    }

    /// The group is read from the server's side of a real connection.
    #[test]
    fn outgoing_requests_negotiate_a_post_quantum_group() {
        let made = rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
        let key = PrivateKeyDer::try_from(made.signing_key.serialize_der()).unwrap();
        let certificate = ureq::tls::Certificate::from_der(made.cert.der()).to_owned();
        for (offers, expected) in [(true, NamedGroup::X25519MLKEM768), (false, NamedGroup::X25519)] {
            let mut provider = identity::provider();
            provider.kx_groups.retain(|group| offers || group.name() != NamedGroup::X25519MLKEM768);
            let config = identity::server_config(made.cert.der(), &key, provider).unwrap();
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = listener.local_addr().unwrap().port();
            let server = thread::spawn(move || {
                let mut stream = rustls::StreamOwned::new(rustls::ServerConnection::new(config).unwrap(), listener.accept().unwrap().0);
                let mut request = [0; 1024];
                let _ = stream.read(&mut request).unwrap();
                stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}").unwrap();
                stream.conn.negotiated_key_exchange_group().unwrap().name()
            });
            let reply = agent(RootCerts::from(vec![certificate.clone()])).get(format!("https://localhost:{port}/")).call().unwrap();
            assert_eq!(reply.status(), 200);
            assert_eq!(server.join().unwrap(), expected);
        }
    }
}
