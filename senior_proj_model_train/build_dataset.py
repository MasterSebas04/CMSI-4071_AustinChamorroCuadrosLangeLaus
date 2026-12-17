from datasets import load_dataset
import json, os

from awa_model.format import make_prompt

ds = load_dataset("jiacheng-ye/nl2bash", revision="refs/convert/parquet")

train_df = ds["train"].to_pandas()
validation_df = ds["validation"].to_pandas()
test_df = ds["test"].to_pandas()

print(train_df.head())

# The prompt format lives in src/awa_model/format.py
def save_jsonl(df, path):
    """Write one example per line: the model gets the bash and learns to write the English."""
    with open(path, "w") as f:
        for _, row in df.iterrows():
            example = {
                "prompt": make_prompt(row["bash"]),
                "completion": " " + row["nl"] + "\n",
            }
            f.write(json.dumps(example) + "\n")


OUT = "data/nl2bash_original"          # where configs/defaults.yaml looks for it
os.makedirs(OUT, exist_ok=True)
save_jsonl(train_df, f"{OUT}/train.jsonl")
save_jsonl(validation_df, f"{OUT}/validation.jsonl")
save_jsonl(test_df, f"{OUT}/test.jsonl")          # only for scripts/evaluate.py, never for training
