"""Collect every run's test results into one table and two charts. Run from senior_proj_model_train/:

    python scripts/compare.py

Reads the test_metrics.json of every run in configs/experiments/ (the model comparison; the
tuning runs from configs/sweep/ are left out) and writes:
    runs/comparison.csv         every model's scores, best first
    runs/comparison.png         original vs fine-tuned, per model
    runs/size_vs_quality.png    model size vs fine-tuned score
"""

import csv
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")                 # no screen on the server: draw straight to a file
import matplotlib.pyplot as plt
import yaml

FINE_TUNED, ORIGINAL = "#257de0", "#f47230"     # blue, orange
plt.rcParams.update({
    "axes.edgecolor": "#c2c2c2", "axes.labelcolor": "#666666", "axes.titlecolor": "#191919",
    "xtick.color": "#666666", "ytick.color": "#666666", "grid.color": "#e7e7e7",
    "axes.spines.top": False, "axes.spines.right": False, "legend.frameon": False,
})

# Only the model comparison: the run folders of configs/experiments/, not the tuning runs
experiments = set()
for config in Path("configs/experiments").glob("*.yaml"):
    experiments.add(yaml.safe_load(config.read_text())["output_dir"])

rows = []
for path in sorted(Path("runs").glob("*/test_metrics.json")):
    if str(path.parent) not in experiments:
        continue
    m = json.loads(path.read_text())
    tuned = m.get("fine_tuned", {})
    rows.append({
        "name": m["name"],
        "model": m["model"],
        "params_millions": round(m["params"] / 1e6),
        "test_examples": m["test_examples"],
        "original_chrf": m["original"]["chrf"],
        "fine_tuned_chrf": tuned.get("chrf"),
        "original_bleu": m["original"]["bleu"],
        "fine_tuned_bleu": tuned.get("bleu"),
    })
if not rows:
    raise SystemExit("No runs/*/test_metrics.json yet. Run scripts/evaluate.py first.")
rows.sort(key=lambda r: r["fine_tuned_chrf"] or 0, reverse=True)

# --- table ---------------------------------------------------------------------
print(f"{'run':40} {'size':>7} {'original':>9} {'fine-tuned':>11}   (chrF, higher is better)")
for r in rows:
    print(f"{r['name']:40} {r['params_millions']:>6}M {r['original_chrf']:>9} "
          f"{r['fine_tuned_chrf'] or '-':>11}")
with open("runs/comparison.csv", "w", newline="") as f:
    writer = csv.DictWriter(f, fieldnames=rows[0].keys())
    writer.writeheader()
    writer.writerows(rows)

# --- chart 1: original vs fine-tuned, best model at the top ----------------------
y = range(len(rows))
fig, ax = plt.subplots(figsize=(8, 0.6 * len(rows) + 1.2))
ax.barh([i - 0.2 for i in y], [r["fine_tuned_chrf"] or 0 for r in rows], height=0.36,
        color=FINE_TUNED, label="fine-tuned")
ax.barh([i + 0.2 for i in y], [r["original_chrf"] for r in rows], height=0.36,
        color=ORIGINAL, label="original (few-shot prompt)")
ax.set_yticks(list(y), [r["name"] for r in rows])
ax.invert_yaxis()
ax.grid(axis="x")
ax.set_axisbelow(True)
ax.set_xlabel("chrF on the test set (higher is better)")
ax.set_title("Bash → English: before and after fine-tuning", loc="left")
ax.legend(loc="lower right")
fig.savefig("runs/comparison.png", dpi=200, bbox_inches="tight")

# --- chart 2: does a bigger model explain better? -------------------------------
tuned = [r for r in rows if r["fine_tuned_chrf"] is not None]
fig, ax = plt.subplots(figsize=(7, 5))
ax.scatter([r["params_millions"] for r in tuned], [r["fine_tuned_chrf"] for r in tuned],
           s=60, color=FINE_TUNED, edgecolor="white", linewidth=2, zorder=3)
for r in tuned:
    ax.annotate(r["name"], (r["params_millions"], r["fine_tuned_chrf"]), fontsize=7,
                color="#191919", xytext=(6, 4), textcoords="offset points")
ax.set_xscale("log")
ax.grid()
ax.set_axisbelow(True)
ax.set_xlabel("parameters (millions, log scale)")
ax.set_ylabel("fine-tuned chrF on the test set")
ax.set_title("Model size vs. explanation quality", loc="left")
fig.savefig("runs/size_vs_quality.png", dpi=200, bbox_inches="tight")

print("Saved runs/comparison.csv, runs/comparison.png, runs/size_vs_quality.png")
