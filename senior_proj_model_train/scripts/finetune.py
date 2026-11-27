"""Train one experiment. Run from senior_proj_model_train/:

    CUDA_VISIBLE_DEVICES=0 python scripts/finetune.py configs/experiments/qwen2.5-coder-0.5b-lora.yaml
"""

import argparse

from awa_model.train import load_config, train

parser = argparse.ArgumentParser()
parser.add_argument("config", help="path to an experiment YAML file")
args = parser.parse_args()

train(load_config(args.config))
