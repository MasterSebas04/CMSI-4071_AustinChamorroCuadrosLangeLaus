//! awa-client: AWA's Client (SDD). The shell plugins call this; it talks to
//! the Inference Daemon (Ollama) over HTTP and prints the answer.
//!     awa-client explain 'tar -czf backup.tar.gz src/'
use std::env;
use std::io::{self, IsTerminal, Read};
use std::time::Duration;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("explain") if args.len() > 1 => explain(&args[1..].join(" ")),
        Some("complete") if args.len() > 1 => complete(&args[1..].join(" ")),
        _ => {
            eprintln!("usage: awa-client explain '<command>' or awa-client complete '<typed>'");
            std::process::exit(2);
        }
    }
}

fn explain(cmd: &str) -> Result<(), Box<dyn std::error::Error>> {
    let url = env::var("AWA_OLLAMA_URL").unwrap_or_else(|_| "http://127.0.0.1:11434".into());
    let model = env::var("AWA_MODEL").unwrap_or_else(|_| "awa-explain".into());
    // MUST match the training format in build_dataset.py
    let prompt = format!("Bash: {cmd}\nEnglish:");

    let reply: serde_json::Value = ureq::post(&format!("{url}/api/generate"))
        .timeout(Duration::from_secs(30))
        .send_json(serde_json::json!({
            "model": model,
            "prompt": prompt,
            "raw": true,      // send the text exactly as given, no chat format
            "stream": false,  // one reply instead of word by word
            "options": { "temperature": 0, "num_predict": 80, "stop": ["\n"] }
        }))?
        .into_json()?;

    let text = reply["response"].as_str().unwrap_or_default();
    println!("{}", text.lines().next().unwrap_or_default().trim());
    Ok(())
}

//     printf 'mkdir demo\n' | awa-client complete 'cd d'
fn complete(typed: &str) -> Result<(), Box<dyn std::error::Error>> {
    let url = env::var("AWA_OLLAMA_URL").unwrap_or_else(|_| "http://127.0.0.1:11434".into());
    let model = env::var("AWA_COMPLETE_MODEL").unwrap_or_else(|_| "qwen2.5-coder:0.5b-base".into());

    let mut history = String::new();
    if !io::stdin().is_terminal() {
        io::stdin().read_to_string(&mut history)?;
    }
    let dir = env::current_dir().map(|d| d.display().to_string()).unwrap_or_default();

    // Don't end the prompt halfway through a word: the model works in word
    // pieces, and given "git com" it continues the piece "com" badly ("git
    // comit"). So send only the whole words ("git"), let the model write the
    // rest, and keep the answer only if it still starts with what was typed.
    let head = whole_words(typed);

    // A pretend terminal session. The model continues the last line.
    let mut prompt = format!("# zsh session in {dir}\n");
    for line in history.lines().filter(|l| !l.trim().is_empty()) {
        prompt += &format!("$ {}\n", line.trim());
    }
    prompt += if head.is_empty() { "$".to_string() } else { format!("$ {head}") }.as_str();

    // Give up quickly: a suggestion that arrives late is worse than none
    // (SRS 2.1.5.1: 2.5 s). AWA_COMPLETE_TIMEOUT_MS changes it.
    let timeout_ms: u64 = env::var("AWA_COMPLETE_TIMEOUT_MS")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(2500);

    let reply: serde_json::Value = ureq::post(&format!("{url}/api/generate"))
        .timeout(Duration::from_millis(timeout_ms))
        .send_json(serde_json::json!({
            "model": model,
            "prompt": prompt,
            "raw": true,
            "stream": false,
            "keep_alive": "30m",   // stay loaded, so the demo doesn't wait for a reload
            "options": { "temperature": 0, "num_predict": 30, "stop": ["\n"] }
        }))?
        .into_json()?;

    // Only the first line, without a trailing \r or spaces: it's one command.
    let rest = reply["response"].as_str().unwrap_or_default();
    let rest = rest.lines().next().unwrap_or_default().trim_end();
    let line = if head.is_empty() { rest.trim_start().to_string() } else { format!("{head}{rest}") };

    // Print the whole line only if it extends exactly what was typed;
    // otherwise print nothing (no suggestion).
    if line.starts_with(typed) && line.len() > typed.len() {
        println!("{line}");
    }
    Ok(())
}

/// What was typed, minus the word still being typed and any trailing spaces:
/// "git com" -> "git", "ssh " -> "ssh", "git" -> "".
fn whole_words(typed: &str) -> &str {
    let done = if typed.ends_with(char::is_whitespace) {
        typed
    } else {
        match typed.rfind(char::is_whitespace) {
            Some(i) => &typed[..i],
            None => "",
        }
    };
    done.trim_end()
}

#[cfg(test)]
mod tests {
    use super::whole_words;

    #[test]
    fn cuts_back_to_whole_words() {
        assert_eq!(whole_words("git com"), "git");
        assert_eq!(whole_words("git commit -"), "git commit");
        assert_eq!(whole_words("ssh "), "ssh");
        assert_eq!(whole_words("ls  "), "ls");
        assert_eq!(whole_words("git"), "");
        assert_eq!(whole_words(""), "");
    }
}