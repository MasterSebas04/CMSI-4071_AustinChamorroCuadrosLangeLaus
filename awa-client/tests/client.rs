//! Tests for awa-client. They run the real program against a tiny fake Ollama, so
//! neither Ollama nor the model is needed:
//!     cargo test

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::{Command, Output};
use std::thread::{self, JoinHandle};

use serde_json::{Value, json};

/// What the fake Ollama was asked.
struct Request {
    line: String, // "POST /api/generate HTTP/1.1"
    body: Value,
}

/// Start a fake Ollama that answers one request with `status` and `body`.
/// Gives back its address, and the request it got once you join the thread.
fn fake_ollama(status: &'static str, body: String) -> (String, JoinHandle<Request>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap(); // port 0: any free one
    let url = format!("http://{}", listener.local_addr().unwrap());
    let server = thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let request = read_request(&mut stream);
        write!(
            stream,
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
        .unwrap();
        request
    });
    (url, server)
}

fn read_request(stream: &mut TcpStream) -> Request {
    let mut data = Vec::new();
    let mut chunk = [0; 4096];
    loop {
        let n = stream.read(&mut chunk).unwrap();
        data.extend_from_slice(&chunk[..n]);
        let text = String::from_utf8_lossy(&data);
        if let Some((head, body)) = text.split_once("\r\n\r\n") {
            let length: usize = head
                .lines()
                .filter_map(|l| l.split_once(':'))
                .find(|(name, _)| name.eq_ignore_ascii_case("content-length"))
                .map_or(0, |(_, value)| value.trim().parse().unwrap());
            if body.len() >= length {
                return Request {
                    line: head.lines().next().unwrap().to_string(),
                    body: serde_json::from_str(body).unwrap(),
                };
            }
        }
        assert!(n > 0, "the request ended early");
    }
}

/// Run awa-client. `url: None` leaves AWA_OLLAMA_URL unset.
fn awa_client(args: &[&str], url: Option<&str>, model: Option<&str>) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_awa-client"));
    command.args(args).env_remove("AWA_OLLAMA_URL").env_remove("AWA_MODEL");
    if let Some(url) = url {
        command.env("AWA_OLLAMA_URL", url);
    }
    if let Some(model) = model {
        command.env("AWA_MODEL", model);
    }
    command.output().unwrap()
}

fn stdout(output: &Output) -> String {
    String::from_utf8(output.stdout.clone()).unwrap()
}

/// What awa-client prints when the model's reply is `response`.
fn answer_for(response: &str) -> String {
    let (url, server) = fake_ollama("200 OK", json!({ "response": response }).to_string());
    let output = awa_client(&["explain", "ls"], Some(&url), None);
    server.join().unwrap();
    assert!(output.status.success());
    stdout(&output)
}

// --- the request ---------------------------------------------------------------

#[test]
fn asks_with_the_prompt_the_model_was_trained_on() {
    let (url, server) = fake_ollama("200 OK", json!({ "response": "x" }).to_string());
    awa_client(&["explain", "tar -czf a.tar.gz src/"], Some(&url), None);
    let request = server.join().unwrap();

    assert_eq!(request.line, "POST /api/generate HTTP/1.1");
    assert_eq!(request.body["prompt"], "Bash: tar -czf a.tar.gz src/\nEnglish:");
    assert_eq!(request.body["model"], "awa-explain");
    assert_eq!(request.body["raw"], true);
    assert_eq!(request.body["stream"], false);
    assert_eq!(request.body["options"]["temperature"], 0);
    assert_eq!(request.body["options"]["num_predict"], 80);
    assert_eq!(request.body["options"]["stop"], json!(["\n"]));
}

#[test]
fn awa_model_picks_the_model() {
    let (url, server) = fake_ollama("200 OK", json!({ "response": "x" }).to_string());
    awa_client(&["explain", "ls"], Some(&url), Some("other:7b"));
    assert_eq!(server.join().unwrap().body["model"], "other:7b");
}

#[test]
fn unquoted_words_are_joined() {
    let (url, server) = fake_ollama("200 OK", json!({ "response": "x" }).to_string());
    awa_client(&["explain", "git", "log", "-1"], Some(&url), None);
    assert_eq!(server.join().unwrap().body["prompt"], "Bash: git log -1\nEnglish:");
}

#[test]
fn special_characters_arrive_unchanged() {
    let command = "grep -E \"a|b\" 'c\\d' $HOME/é\t{}\necho 日本";
    let (url, server) = fake_ollama("200 OK", json!({ "response": "x" }).to_string());
    awa_client(&["explain", command], Some(&url), None);
    assert_eq!(server.join().unwrap().body["prompt"], format!("Bash: {command}\nEnglish:"));
}

// --- the answer ----------------------------------------------------------------

#[test]
fn prints_the_answer_without_spaces_around_it() {
    assert_eq!(answer_for("  list the files  "), "list the files\n");
}

#[test]
fn prints_only_the_first_line() {
    assert_eq!(answer_for(" first\nBash: second\nthird"), "first\n");
}

#[test]
fn prints_non_english_characters() {
    assert_eq!(answer_for("muestra “año” 日本"), "muestra “año” 日本\n");
}

// awa-explain.plugin.zsh treats an empty line as "no answer".
#[test]
fn an_empty_or_missing_answer_prints_an_empty_line() {
    assert_eq!(answer_for(""), "\n");
    let (url, server) = fake_ollama("200 OK", json!({ "done": true }).to_string());
    let output = awa_client(&["explain", "ls"], Some(&url), None);
    server.join().unwrap();
    assert_eq!(stdout(&output), "\n");
}

// --- when something is wrong -----------------------------------------------------

/// It must fail, print nothing as an answer, and mention `reason`.
fn assert_fails(output: &Output, reason: &str) {
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(1), "{stderr}");
    assert_eq!(stdout(output), "");
    assert!(stderr.contains(reason), "expected {reason:?} in: {stderr}");
}

#[test]
fn model_not_loaded_is_a_404() {
    let (url, server) = fake_ollama("404 Not Found", json!({ "error": "model not found" }).to_string());
    let output = awa_client(&["explain", "ls"], Some(&url), None);
    server.join().unwrap();
    assert_fails(&output, "404");
}

#[test]
fn a_reply_that_is_not_json_fails() {
    let (url, server) = fake_ollama("200 OK", "<html>not ollama</html>".into());
    let output = awa_client(&["explain", "ls"], Some(&url), None);
    server.join().unwrap();
    assert_fails(&output, "Error");
}

// The README's troubleshooting table tells users to look for these words.
#[test]
fn ollama_not_running_is_a_connect_error() {
    // Take a free port, then let it go, so nothing is listening there.
    let port = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let output = awa_client(&["explain", "ls"], Some(&format!("http://127.0.0.1:{port}")), None);
    assert_fails(&output, "Connect error");
}

#[test]
fn wrong_arguments_show_the_usage() {
    for args in [&[][..], &["explain"][..], &["complete"][..], &["--help"][..]] {
        let output = awa_client(args, None, None);
        assert_eq!(output.status.code(), Some(2), "{args:?}");
        assert_eq!(stdout(&output), "");
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert_eq!(stderr, "usage: awa-client explain '<command>' or awa-client complete '<typed>'\n");
    }
}
