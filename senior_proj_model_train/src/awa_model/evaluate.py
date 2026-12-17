"""Score one experiment on the test set: its original model (few-shot) and its fine-tuned model.

Both explain every test command, and the answers are compared with NL2Bash's reference
explanations using chrF and BLEU. The results go into the run's output_dir:
    test_predictions.jsonl   every prompt, the reference, and each model's answer
    test_metrics.json        the scores, plus the model's size

scripts/evaluate.py calls evaluate(); scripts/compare.py collects every run's results.
"""

import json
import random
from pathlib import Path

import sacrebleu
import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer

from awa_model.format import FEW_SHOT


def load_test(config, limit=None, test_path=None):
    """The test examples, or a fixed random sample of `limit` of them (same sample every time).
    test_path picks a different file than the config's test set."""
    path = test_path or config["data"].get("test", "data/nl2bash_original/test.jsonl")
    if not Path(path).exists():
        raise FileNotFoundError(f"{path} not found. Run build_dataset.py first, "
                                "from senior_proj_model_train/.")
    with open(path) as f:
        examples = [json.loads(line) for line in f]
    if limit:
        examples = random.Random(0).sample(examples, min(limit, len(examples)))
    return examples


def generate(model, tokenizer, prompts, batch_size=32):
    """The model's one-line answer to each prompt (greedy, so the same answer every time)."""
    answers = []
    for i in range(0, len(prompts), batch_size):
        batch = tokenizer(prompts[i:i + batch_size], return_tensors="pt", padding=True).to(model.device)
        with torch.no_grad():
            out = model.generate(**batch, max_new_tokens=64, do_sample=False,
                                 pad_token_id=tokenizer.pad_token_id)
        for tokens in out[:, batch["input_ids"].shape[1]:]:      # only the newly written tokens
            text = tokenizer.decode(tokens, skip_special_tokens=True)
            answers.append(text.strip().split("\n")[0])
    return answers


def score(answers, references):
    """chrF (character overlap, the headline score) and BLEU (word overlap). 0-100, higher is better."""
    return {
        "chrf": round(sacrebleu.corpus_chrf(answers, [references]).score, 2),
        "bleu": round(sacrebleu.corpus_bleu(answers, [references]).score, 2),
    }


def evaluate(config, limit=None, test_path=None, name="test"):
    """Score one experiment's original and fine-tuned model, and save the results as
    <name>_predictions.jsonl and <name>_metrics.json."""
    examples = load_test(config, limit, test_path)
    prompts = [ex["prompt"] for ex in examples]
    references = [ex["completion"].strip() for ex in examples]

    # Left padding: in a batch, every prompt then ends exactly where its answer starts.
    tokenizer = AutoTokenizer.from_pretrained(config["model"], padding_side="left")
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    model = AutoModelForCausalLM.from_pretrained(config["model"], dtype=torch.bfloat16).to("cuda")

    results = {
        "name": config["name"],
        "model": config["model"],
        "params": sum(p.numel() for p in model.parameters()),
        "test_examples": len(examples),
    }
    answers = {"original": generate(model, tokenizer, [FEW_SHOT + p for p in prompts])}

    out = Path(config["output_dir"])
    if (out / "adapter").exists():
        model = PeftModel.from_pretrained(model, str(out / "adapter"))
        answers["fine_tuned"] = generate(model, tokenizer, prompts)
    else:
        print(f"No adapter in {out}/ yet: scoring the original model only.")

    for kind, outputs in answers.items():
        results[kind] = score(outputs, references)

    out.mkdir(parents=True, exist_ok=True)
    with open(out / f"{name}_predictions.jsonl", "w") as f:
        for i, prompt in enumerate(prompts):
            row = {"prompt": prompt, "reference": references[i]}
            row.update({kind: outputs[i] for kind, outputs in answers.items()})
            f.write(json.dumps(row) + "\n")
    (out / f"{name}_metrics.json").write_text(json.dumps(results, indent=2))
    return results
