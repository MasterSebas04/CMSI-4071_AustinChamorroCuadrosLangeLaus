"""Fine-tune one model with LoRA, using the settings in an experiment config.

Nothing runs when this file is imported. scripts/finetune.py calls train().
"""

import json
from pathlib import Path

import yaml
from datasets import load_dataset
from peft import LoraConfig
from transformers import AutoModelForCausalLM, AutoTokenizer
from trl import SFTConfig, SFTTrainer


def load_config(path):
    """Read configs/defaults.yaml, then the experiment file on top of it. The experiment wins."""
    with open("configs/defaults.yaml") as f:
        config = yaml.safe_load(f)
    with open(path) as f:
        experiment = yaml.safe_load(f)
    for key, value in experiment.items():
        if isinstance(value, dict):
            config.setdefault(key, {}).update(value)   # override only the settings it lists
        else:
            config[key] = value
    return config


def load_data(config):
    """Load train.jsonl and validation.jsonl (one {"prompt": ..., "completion": ...} per line)."""
    for split in ("train", "validation"):
        path = config["data"][split]
        if not Path(path).exists():
            raise FileNotFoundError(f"{path} not found. Build the dataset first, "
                                    "and run from senior_proj_model_train/.")
    # load_dataset("json") always names a single file's rows "train"; that's just a label
    train_data = load_dataset("json", data_files=config["data"]["train"], split="train")
    validation_data = load_dataset("json", data_files=config["data"]["validation"], split="train")
    return train_data, validation_data




def train(config):
    """Train one experiment and save the adapter, metrics and config in output_dir."""
    if config["lora"]["load_in_4bit"]:
        raise NotImplementedError("QLoRA (load_in_4bit: true) isn't set up yet")

    train_data, validation_data = load_data(config)     # check the data BEFORE the slow model download
    out = Path(config["output_dir"])
    out.mkdir(parents=True, exist_ok=True)
    (out / "config.yaml").write_text(yaml.safe_dump(config, sort_keys=False))  # record of this run

    # Note: Qwen3.5 is image+text and won't load with AutoModelForCausalLM; we'll handle it later.
    tokenizer = AutoTokenizer.from_pretrained(config["model"])
    model = AutoModelForCausalLM.from_pretrained(config["model"])

    lora = config["lora"]
    t = config["training"]
    trainer = SFTTrainer(
        model=model,
        processing_class=tokenizer,
        train_dataset=train_data,
        eval_dataset=validation_data,
        peft_config=LoraConfig(              # train a small add-on instead of the whole model
            r=lora["rank"],
            lora_alpha=lora["alpha"],
            lora_dropout=lora["dropout"],
            target_modules="all-linear",
            task_type="CAUSAL_LM",
        ),
        args=SFTConfig(
            output_dir=str(out),
            num_train_epochs=t["epochs"],
            learning_rate=t["learning_rate"],
            per_device_train_batch_size=t["batch_size"],
            max_length=t["max_seq_length"],
            seed=t["seed"],
            bf16=True,
            # BOOK KEEPING JUST FOR CHECKING
            eval_strategy="epoch",           # check validation loss after every epoch
            save_strategy="epoch",           # keep a checkpoint so a crash doesn't lose everything
            save_total_limit=1,
            logging_steps=25,                # print training loss every 25 steps
            report_to="none",
        ),
    )
    trainer.train()

    trainer.save_model(str(out / "adapter"))
    metrics = trainer.evaluate()
    (out / "metrics.json").write_text(json.dumps(metrics, indent=2))
    print(f"Done. Adapter, metrics.json and config.yaml are in {out}/")
