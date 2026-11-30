from datasets import load_dataset
import json, os

ds = load_dataset("jiacheng-ye/nl2bash", revision="refs/convert/parquet")

train_df = ds["train"].to_pandas()
validation_df = ds["validation"].to_pandas()
test_df = ds["test"].to_pandas()

print(train_df.head())

# The prompt format here MUST match _awa_explain_text in AWA code/awa-explain.plugin.zsh
def save_jsonl(df, path):
    """Write one example per line: the model gets the bash and learns to write the English."""
    with open(path, "w") as f:
        for _, row in df.iterrows():
            example = {
                "prompt": "Bash: " + row["bash"] + "\nEnglish:",
                "completion": " " + row["nl"] + "\n",
            }
            f.write(json.dumps(example) + "\n")


os.makedirs("data", exist_ok=True)
save_jsonl(train_df, "data/train.jsonl")
save_jsonl(validation_df, "data/validation.jsonl")
