"""Compare two models side by side: type a bash command, both explain it.

Run from senior_proj_model_train/:
    CUDA_VISIBLE_DEVICES=0 python scripts/compare_gradio_app.py
then open the link it prints (VS Code forwards the port for you).

Every config in configs/experiments/ shows up in the dropdowns as the original
model, and also as the fine-tuned one once runs/<name>/adapter exists.
Train another model and restart the app to see it in the list.
"""

from pathlib import Path
import os

import gradio as gr
import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer

from awa_model.format import FEW_SHOT, make_prompt
from awa_model.train import load_config

os.chdir(Path(__file__).resolve().parent.parent)


def find_models():
    """Return {dropdown label: (base model name, adapter folder or None)}."""
    models = {}
    for path in sorted(Path("configs/experiments").glob("*.yaml")):
        config = load_config(path)
        models[f"{config['model']}  (original)"] = (config["model"], None)
        adapter = Path(config["output_dir"]) / "adapter"
        if adapter.exists():
            models[f"{config['name']}  (fine-tuned)"] = (config["model"], adapter)
    return models


MODELS = find_models()
loaded = {}   # label -> (model, tokenizer); each model loads the first time you pick it


def get_model(label):
    if label not in loaded:
        base, adapter = MODELS[label]
        tokenizer = AutoTokenizer.from_pretrained(base)
        model = AutoModelForCausalLM.from_pretrained(base, dtype=torch.bfloat16).to("cuda")
        if adapter is not None:
            model = PeftModel.from_pretrained(model, str(adapter))
        loaded[label] = (model, tokenizer)
    return loaded[label]


def explain(label, command):
    """One model's explanation of one command."""
    if not command.strip():
        return ""
    try:
        model, tokenizer = get_model(label)
    except Exception as e:                       # e.g. Qwen3.5 doesn't load this way yet
        return f"Couldn't load this model: {e}"

    prompt = make_prompt(command)                 # the same format the models were trained on
    if MODELS[label][1] is None:                  # original model: instruction + examples first
        prompt = FEW_SHOT + prompt
    inputs = tokenizer(prompt, return_tensors="pt").to("cuda")
    with torch.no_grad():
        out = model.generate(**inputs, max_new_tokens=100, do_sample=False,
                             pad_token_id=tokenizer.pad_token_id)
    answer = tokenizer.decode(out[0][inputs["input_ids"].shape[1]:], skip_special_tokens=True)
    return answer.strip().split("\n")[0] or "(no answer)"


def explain_both(left_label, right_label, command):
    return explain(left_label, command), explain(right_label, command)


# Start with a fine-tuned model on the right and its original on the left, if there is one.
labels = list(MODELS)
fine_tuned = [label for label in labels if label.endswith("(fine-tuned)")]
if fine_tuned:
    default_right = fine_tuned[0]
    default_left = f"{MODELS[default_right][0]}  (original)"
else:
    default_left, default_right = labels[0], labels[1]


with gr.Blocks(title="Model comparison") as app:
    gr.Markdown("## Bash → English: compare two models\n"
                "Pick a model on each side, type a bash command, press **Explain** (or Enter).")

    command = gr.Textbox(label="Bash command", placeholder="tar -czf backup.tar.gz src/")
    button = gr.Button("Explain", variant="primary")

    with gr.Row():
        with gr.Column():
            left_model = gr.Dropdown(labels, value=default_left, label="Left model")
            left_answer = gr.Textbox(label="Left model says", lines=4)
        with gr.Column():
            right_model = gr.Dropdown(labels, value=default_right, label="Right model")
            right_answer = gr.Textbox(label="Right model says", lines=4)

    gr.Examples(
        ["tar -czf backup.tar.gz src/",
         'find . -name "*.log" -mtime +7 -delete',
         "du -sh * | sort -h",
         "grep -rn TODO src/",
         "chmod +x run.sh"],
        inputs=command,
    )

    inputs = [left_model, right_model, command]
    outputs = [left_answer, right_answer]
    button.click(explain_both, inputs, outputs)
    command.submit(explain_both, inputs, outputs)


if __name__ == "__main__":
    app.launch()
