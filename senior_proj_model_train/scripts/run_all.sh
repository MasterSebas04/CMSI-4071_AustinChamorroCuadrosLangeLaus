#!/usr/bin/env bash
# Train and evaluate every experiment, one after another, on one GPU, then compare them.
# Run from senior_proj_model_train/, inside tmux so it keeps going if you disconnect:
#
#     GPU=0 bash scripts/run_all.sh                          # every config in configs/experiments/
#     GPU=0 bash scripts/run_all.sh configs/sweep/*.yaml     # or only the configs you list
#
# Runs that are already trained (runs/<name>/adapter exists) aren't trained again, and runs
# that already have a fine-tuned test score aren't scored again: delete those to redo them.
# Each step's output goes to runs/<name>/train.log and eval.log. If one model fails, the
# failure is logged and the queue moves on to the next model.

export CUDA_VISIBLE_DEVICES=${GPU:-0}

# [ -f data/test.jsonl ] || { echo "data/test.jsonl missing: run 'python build_dataset.py' here first"; exit 1; }
python -c "import sacrebleu, matplotlib" 2>/dev/null || { echo "Run 'pip install sacrebleu matplotlib' first"; exit 1; }

configs=("$@")
[ ${#configs[@]} -eq 0 ] && configs=(configs/experiments/*.yaml)

failed=()
for c in "${configs[@]}"; do
  out=$(python -c "import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))['output_dir'])" "$c")
  mkdir -p "$out"
  echo "=== $(date +%H:%M)  $c"

  if [ -d "$out/adapter" ]; then
    echo "    already trained"
  elif ! python scripts/finetune.py "$c" > "$out/train.log" 2>&1; then
    echo "    TRAINING FAILED: see $out/train.log"; failed+=("$c"); continue
  fi

  if grep -qs '"fine_tuned"' "$out/test_metrics.json"; then
    echo "    already evaluated"
  elif ! python scripts/evaluate.py "$c" > "$out/eval.log" 2>&1; then
    echo "    EVALUATION FAILED: see $out/eval.log"; failed+=("$c"); continue
  fi
  echo "    done"
done

echo "=== $(date +%H:%M)  comparing"
python scripts/compare.py
if [ ${#failed[@]} -gt 0 ]; then printf 'Failed: %s\n' "${failed[@]}"; fi
