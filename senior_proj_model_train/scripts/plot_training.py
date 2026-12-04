"""Plot training and validation loss from a finished run, and print the per-epoch numbers.

    python scripts/plot_training.py                                  # the default run below
    python scripts/plot_training.py runs/qwen2.5-coder-1.5b-lora     # or pick a run

Saves loss.png inside the run folder.
"""
import json
import os
import sys
from pathlib import Path

import matplotlib
matplotlib.use("Agg")                 # no screen on the server: draw straight to a file
import matplotlib.pyplot as plt

os.chdir(Path(__file__).resolve().parent.parent)   # work from senior_proj_model_train/

run = Path(sys.argv[1] if len(sys.argv) > 1 else "runs/qwen2.5-coder-1.5b-lora")
# The newest checkpoint's trainer_state.json has the whole history.
state_file = max(run.glob("checkpoint-*/trainer_state.json"),
                 key=lambda p: int(p.parent.name.split("-")[1]))
history = json.loads(state_file.read_text())["log_history"]

train = [(h["epoch"], h["loss"]) for h in history if "loss" in h]
val = [(h["epoch"], h["eval_loss"]) for h in history if "eval_loss" in h]

for h in history:
    if "eval_loss" in h:
        print(f"epoch {h['epoch']:.0f}: validation loss {h['eval_loss']:.3f}, "
              f"token accuracy {h.get('eval_mean_token_accuracy', float('nan')):.1%}")

plt.plot(*zip(*train), label="training loss")
plt.plot(*zip(*val), "o-", label="validation loss")
plt.xlabel("epoch")
plt.ylabel("loss")
plt.title(run.name)
plt.legend()
plt.savefig(run / "loss.png", dpi=200, bbox_inches="tight")
print(f"Saved {run / 'loss.png'}")
