//! awa-client: AWA's Client (SDD). The shell plugins call this; it talks to
//! the Inference Daemon (Ollama) over HTTP and prints the answer.
//!     awa-client explain 'tar -czf backup.tar.gz src/'
use std::env;
use std::time::Duration;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("explain") if args.len() > 1 => explain(&args[1..].join(" ")),
        // later, for TAS: Some("complete") => ...
        _ => {
            eprintln!("usage: awa-client explain '<command>'");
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