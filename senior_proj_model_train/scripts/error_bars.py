"""Error bars for the test scores. Run from senior_proj_model_train/:

    python scripts/error_bars.py runs                    # NL2Bash runs, test set
    python scripts/error_bars.py runs/alfa               # ALFA runs, test set
    python scripts/error_bars.py runs/alfa validation    # ALFA runs, the bigger validation set

Everything it prints is also saved, e.g. runs/alfa/error_bars_test.txt.
"""
import json
import random
import sys
from pathlib import Path

import numpy as np
from sacrebleu.metrics import CHRF

N = 2000   # how many times we re-pick the test set
metric = CHRF()

lines = []   # everything printed, saved to a file at the end


def say(text):
    """Print a line and keep it for the output file."""
    print(text)
    lines.append(text)


def load_run(path):
    """The fine-tuned answers, the original model's answers, and the reference answers."""
    fine_tuned = []
    original = []
    references = []
    with open(path) as f:
        for line in f:
            row = json.loads(line)
            fine_tuned.append(row["fine_tuned"])
            original.append(row["original"])
            references.append(row["reference"])
    return fine_tuned, original, references


def chrf_counts(answers, references):
    """chrF's character-match counts for each answer: one row per test example."""
    return np.array(metric._extract_corpus_statistics(answers, [references]))


def chrf_from_counts(counts, picked):
    """chrF on only the picked test examples: add up their counts, then turn that into a score.
    Gives exactly the same number as sacrebleu.corpus_chrf on those examples."""
    return metric._compute_score_from_stats(counts[picked].sum(axis=0).tolist()).score


def win_percent(a, b):
    """On what percent of the picks model a scored higher than model b."""
    wins = 0
    for i in range(N):
        if scores[a][i] > scores[b][i]:
            wins += 1
    return 100 * wins / N


def verdict(percent):
    if percent >= 95:
        return "really better"
    return "can't tell apart"


# 1. Load every run in the folder: its fine-tuned model and its original model
#    (they all use the same test set, so the same references)
folder = Path(sys.argv[1])
which = sys.argv[2] if len(sys.argv) > 2 else "test"     # "test" or "validation"
runs = {}
for path in sorted(folder.glob(f"*/{which}_predictions.jsonl")):
    fine_tuned, original, references = load_run(path)
    name = path.parent.name
    runs[name] = fine_tuned
    runs[name + " (original)"] = original

# Count chrF's matches for every answer once. Scoring a pick then only adds up the counts of
# the picked answers, which is why 2000 picks take seconds instead of an hour.
counts = {}
for name, answers in runs.items():
    counts[name] = chrf_counts(answers, references)


# 2. Make N random picks of the test set: same size, and an example can be picked twice
random.seed(0)
size = len(references)
picks = []
for _ in range(N):
    picks.append(random.choices(range(size), k=size))


# 3. Score every model on every pick
scores = {}
for name in runs:
    scores[name] = []
    for pick in picks:
        scores[name].append(chrf_from_counts(counts[name], pick))


# 4. Each model's real score (whole test set), with the middle 95% of its N scores
all_examples = list(range(size))
full = {}
for name in runs:
    full[name] = chrf_from_counts(counts[name], all_examples)

say(f"{folder}, {which} set: {size} examples, {N} picks")
say("run: chrF (95% interval)")
for name in sorted(full, key=full.get, reverse=True):     # best first
    sorted_scores = sorted(scores[name])
    low = sorted_scores[int(N * 0.025)]
    high = sorted_scores[int(N * 0.975)]
    say(f"  {name}: {full[name]:.1f} ({low:.1f} to {high:.1f})")


# 5. Head to head: on how many picks does the best model beat each other model?
best = max(full, key=full.get)
say(f"\nHow often {best} wins on the same pick:")
for name in runs:
    if name != best:
        percent = win_percent(best, name)
        say(f"  vs {name}: {percent:.0f}% -> {verdict(percent)}")


# 6. Did fine-tuning help? Each fine-tuned model against its own original
say("\nHow often each fine-tuned model beats its original, on the same pick:")
for name in runs:
    if not name.endswith(" (original)"):
        percent = win_percent(name, name + " (original)")
        say(f"  {name}: {percent:.0f}% -> {verdict(percent)}")


# 7. Save everything printed above
out_file = folder / f"error_bars_{which}.txt"
out_file.write_text("\n".join(lines) + "\n")
print(f"\nSaved to {out_file}")
