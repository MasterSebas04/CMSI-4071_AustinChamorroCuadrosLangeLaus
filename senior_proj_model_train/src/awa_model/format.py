"""The prompt format, defined once.

Everything that talks to a model builds its prompt here: build_dataset.py (training data),
evaluate.py and compare_gradio_app.py. The Rust client (awa-client/src/main.rs) can't import Python,
so it repeats make_prompt by hand: change both together, then rebuild the data and retrain.
"""


def make_prompt(command):
    """What the model sees before it explains `command`. The answer follows on the same line."""
    return f"Bash: {command}\nEnglish:"


# The original (not fine-tuned) models never saw this format, so they get an instruction and a
# few worked examples first (few-shot). Fine-tuned models get make_prompt() alone.
FEW_SHOT = (
    "Explain each bash command in one plain English sentence.\n\n"
    "Bash: ls -la\nEnglish: List all files, including hidden ones, with details\n\n"
    "Bash: mkdir -p logs/old\nEnglish: Create the directory logs/old and any missing parent directories\n\n"
    "Bash: cp -r src/ backup/\nEnglish: Copy the src directory and everything in it into backup\n\n"
)
