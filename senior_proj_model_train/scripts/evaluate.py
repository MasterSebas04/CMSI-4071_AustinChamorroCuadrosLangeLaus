"""Score one experiment on the test set. Run from senior_proj_model_train/:

    CUDA_VISIBLE_DEVICES=0 python scripts/evaluate.py configs/experiments/qwen2.5-coder-1.5b-lora.yaml
    CUDA_VISIBLE_DEVICES=0 python scripts/evaluate.py configs/experiments/qwen2.5-coder-1.5b-lora.yaml --limit 50

--limit uses a fixed random sample of the test set: good for a quick check, not for final numbers.
Writes test_predictions.jsonl and test_metrics.json into the run's output_dir.

To score on a different file, without overwriting the test results:

    CUDA_VISIBLE_DEVICES=0 python scripts/evaluate.py configs/alfa/qwen2.5-coder-1.5b.yaml \
        --test data/nl2bash_alfa/validation_unseen.jsonl --name validation

That writes validation_predictions.jsonl and validation_metrics.json instead.
"""

import argparse
import json

from awa_model.evaluate import evaluate
from awa_model.train import load_config

parser = argparse.ArgumentParser()
parser.add_argument("config", help="path to an experiment YAML file")
parser.add_argument("--limit", type=int, help="only score this many test commands")
parser.add_argument("--test", help="score on this file instead of the config's test set")
parser.add_argument("--name", default="test", help="save as <name>_predictions.jsonl and <name>_metrics.json")
args = parser.parse_args()

print(json.dumps(evaluate(load_config(args.config), args.limit, args.test, args.name), indent=2))
