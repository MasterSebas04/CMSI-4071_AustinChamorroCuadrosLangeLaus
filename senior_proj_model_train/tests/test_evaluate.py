"""src/awa_model/evaluate.py and scripts/evaluate.py"""

import json
import types

import numpy as np
import pytest

from conftest import write_jsonl

PROMPT = "Bash: {}\nEnglish:"


@pytest.fixture
def config(project):
    write_jsonl("data/t.jsonl", [{"prompt": PROMPT.format(i), "completion": f" answer {i}\n"} for i in range(10)])
    return {"name": "tiny", "model": "me/tiny", "output_dir": "runs/tiny", "data": {"test": "data/t.jsonl"}}


# --- load_test -------------------------------------------------------------------

def test_load_test_reads_every_example(config):
    from awa_model.evaluate import load_test
    examples = load_test(config)
    assert len(examples) == 10
    assert examples[3] == {"prompt": PROMPT.format(3), "completion": " answer 3\n"}


def test_limit_picks_the_same_sample_every_time(config):
    from awa_model.evaluate import load_test
    sample = load_test(config, limit=4)
    assert len(sample) == 4
    assert sample == load_test(config, limit=4)
    assert sample != load_test(config)[:4]                  # random, not just the first ones
    assert len(load_test(config, limit=500)) == 10          # more than there are: all of them


def test_another_file_can_be_used(config):
    from awa_model.evaluate import load_test
    write_jsonl("other.jsonl", [{"prompt": "x", "completion": "y"}])
    assert load_test(config, test_path="other.jsonl") == [{"prompt": "x", "completion": "y"}]


def test_missing_file_says_what_to_do(config):
    from awa_model.evaluate import load_test
    with pytest.raises(FileNotFoundError, match="nope.jsonl.*build_dataset.py"):
        load_test(config, test_path="nope.jsonl")


# --- generate ----------------------------------------------------------------------

class Batch(dict):
    def to(self, device):
        return self


class FakeTokenizer:
    """One number per character. Pads on the left, like evaluate() asks for."""
    pad_token_id = 0

    def __init__(self):
        self.batch_sizes = []

    def __call__(self, prompts, return_tensors, padding):
        self.batch_sizes.append(len(prompts))
        width = max(map(len, prompts))
        return Batch(input_ids=np.array([[0] * (width - len(p)) + [ord(c) for c in p] for p in prompts]))

    def decode(self, tokens, skip_special_tokens):
        return "".join(chr(t) for t in tokens if t)


class FakeModel:
    """Writes `reply(prompt)` after each prompt."""
    device = "cpu"

    def __init__(self, reply):
        self.reply = reply

    def generate(self, input_ids, **settings):
        self.settings = settings
        replies = [self.reply("".join(chr(t) for t in row if t)) for row in input_ids]
        width = max(map(len, replies))
        new = np.array([[ord(c) for c in r] + [0] * (width - len(r)) for r in replies])
        return np.concatenate([input_ids, new], axis=1)


def test_generate_returns_only_the_new_first_line():
    from awa_model.evaluate import generate
    model = FakeModel(lambda prompt: f"  about {prompt}\nBash: something else")
    assert generate(model, FakeTokenizer(), ["ls", "pwd -P"]) == ["about ls", "about pwd -P"]
    assert model.settings["do_sample"] is False             # the same answer every time


def test_generate_works_in_batches_and_keeps_the_order():
    from awa_model.evaluate import generate
    tokenizer = FakeTokenizer()
    prompts = [f"c{i}" for i in range(7)]
    assert generate(FakeModel(str.upper), tokenizer, prompts, batch_size=3) == [p.upper() for p in prompts]
    assert tokenizer.batch_sizes == [3, 3, 1]


def test_generate_empty_answer():
    from awa_model.evaluate import generate
    assert generate(FakeModel(lambda p: "\n"), FakeTokenizer(), ["ls"]) == [""]


# --- score ---------------------------------------------------------------------------

def test_score_rounds_to_two_places():
    from awa_model.evaluate import score
    assert score(["a", "b", "x"], ["a", "b", "c"]) == {"chrf": 66.67, "bleu": 66.67}


# --- evaluate --------------------------------------------------------------------------

@pytest.fixture
def models(fakes, monkeypatch):
    """The original model gets everything wrong, the fine-tuned one everything right.
    Returns the prompts each was given."""
    from awa_model import evaluate as module
    original = fakes["transformers"].AutoModelForCausalLM.from_pretrained.return_value.to.return_value
    original.parameters.return_value = [types.SimpleNamespace(numel=lambda: 1000)] * 3
    tuned = fakes["peft"].PeftModel.from_pretrained.return_value
    given = {}

    def generate(model, tokenizer, prompts):
        kind = "fine_tuned" if model is tuned else "original"
        given[kind] = prompts
        return [f"answer {p.split()[1]}" if kind == "fine_tuned" else "wrong" for p in prompts]

    monkeypatch.setattr(module, "generate", generate)
    return given


def test_evaluate_scores_and_saves_both_models(config, models, project):
    from awa_model.evaluate import evaluate
    (project / "runs/tiny/adapter").mkdir(parents=True)
    results = evaluate(config)

    assert results == {"name": "tiny", "model": "me/tiny", "params": 3000, "test_examples": 10,
                       "original": {"chrf": 0, "bleu": 0}, "fine_tuned": {"chrf": 100, "bleu": 100}}
    assert json.loads((project / "runs/tiny/test_metrics.json").read_text()) == results
    rows = [json.loads(line) for line in (project / "runs/tiny/test_predictions.jsonl").open()]
    assert len(rows) == 10
    assert rows[2] == {"prompt": PROMPT.format(2), "reference": "answer 2",
                       "original": "wrong", "fine_tuned": "answer 2"}


def test_only_the_original_model_gets_the_examples(config, models, project):
    from awa_model.evaluate import evaluate
    from awa_model.format import FEW_SHOT
    (project / "runs/tiny/adapter").mkdir(parents=True)
    evaluate(config)
    assert models["original"][0] == FEW_SHOT + PROMPT.format(0)
    assert models["fine_tuned"][0] == PROMPT.format(0)


def test_not_trained_yet_scores_the_original_only(config, models, project, capsys):
    from awa_model.evaluate import evaluate
    results = evaluate(config)
    assert "fine_tuned" not in results
    assert "No adapter in runs/tiny/" in capsys.readouterr().out


def test_tokenizer_pads_on_the_left(config, models, fakes):
    from awa_model.evaluate import evaluate
    load = fakes["transformers"].AutoTokenizer.from_pretrained
    load.return_value.pad_token = None
    load.return_value.eos_token = "<end>"
    evaluate(config)
    load.assert_called_once_with("me/tiny", padding_side="left")
    assert load.return_value.pad_token == "<end>"           # models without one use the end token


def test_evaluate_script(project, models, run_script, capsys):
    (project / "configs/experiments/tiny.yaml").write_text("name: tiny\nmodel: me/tiny\noutput_dir: runs/tiny\n")
    write_jsonl("mine.jsonl", [{"prompt": PROMPT.format(i), "completion": " x\n"} for i in range(5)])
    run_script("scripts/evaluate.py", "configs/experiments/tiny.yaml",
               "--limit", 2, "--test", "mine.jsonl", "--name", "validation")
    printed = capsys.readouterr().out
    assert json.loads(printed[printed.index("{"):])["test_examples"] == 2
    files = {p.name for p in (project / "runs/tiny").iterdir()}
    assert files == {"validation_metrics.json", "validation_predictions.jsonl"}    # test_* not overwritten
