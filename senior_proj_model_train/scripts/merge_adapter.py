"""Bake the LoRA adapter into the original model, so it's one model again.

    python scripts/merge_adapter.py configs/experiments/qwen2.5-coder-1.5b-lora.yaml
"""
import sys
from pathlib import Path

import torch
from peft import PeftModel
from transformers import AutoModelForCausalLM, AutoTokenizer
import shutil
from huggingface_hub import snapshot_download

from awa_model.train import load_config

# sys.argv[1] is the config file path, e.g. configs/experiments/qwen2.5-coder-1.5b-lora.yaml
# Entered from the command line, e.g. python scripts/merge_adapter.py configs/experiments/qwen2.5-coder-1.5b-lora.yaml
config = load_config(sys.argv[1])
out = Path(config["output_dir"])

model = AutoModelForCausalLM.from_pretrained(config["model"], dtype=torch.bfloat16)
model = PeftModel.from_pretrained(model, str(out / "adapter"))
model = model.merge_and_unload()          # write the adapter's changes into the weights
model.save_pretrained(out / "merged") 

original = Path(snapshot_download(config["model"]))       # the cached copy, no re-download
for name in ["tokenizer.json", "tokenizer_config.json", "vocab.json", "merges.txt"]:
    if (original / name).exists():
        shutil.copy(original / name, out / "merged")
print(f"Saved {out / 'merged'}")