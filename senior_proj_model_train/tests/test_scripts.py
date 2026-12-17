"""build_dataset.py and the scripts that compare, plot, merge and queue runs."""

import csv
import json
import os
import shutil
import subprocess
import sys
import types

import pytest
import yaml

from conftest import ROOT, write_jsonl


def experiment(project, name, model="me/tiny", folder="experiments"):
    path = project / f"configs/{folder}/{name}.yaml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"name: {name}\nmodel: {model}\noutput_dir: runs/{name}\n")
    return path


# --- build_dataset.py --------------------------------------------------------------

class FakeTable:
    """The little of a pandas table that build_dataset.py uses."""

    def __init__(self, rows):
        self.rows = rows

    def to_pandas(self):
        return self

    def head(self):
        return self.rows[:5]

    def iterrows(self):
        return enumerate(self.rows)


@pytest.fixture
def dataset(fakes):
    fakes["datasets"].load_dataset.return_value = {
        split: FakeTable([{"bash": f"echo '{split}' \"é\"", "nl": f"print {split}"}])
        for split in ("train", "validation", "test")}


def test_build_dataset(dataset, run_script, project):
    run_script("build_dataset.py")
    for split in ("train", "validation", "test"):
        rows = [json.loads(line) for line in (project / f"data/nl2bash_original/{split}.jsonl").open()]
        # The completion starts with a space and ends the line, so the model learns to stop.
        assert rows == [{"prompt": f"Bash: echo '{split}' \"é\"\nEnglish:", "completion": f" print {split}\n"}]


def test_default_config_finds_the_built_dataset(dataset, run_script, project):
    run_script("build_dataset.py")
    data = yaml.safe_load((project / "configs/defaults.yaml").read_text())["data"]
    assert [path for path in data.values() if not (project / path).exists()] == []


# --- compare.py ----------------------------------------------------------------------

def metrics(project, name, original, fine_tuned=None, params=1_500_000_000):
    m = {"name": name, "model": "me/tiny", "params": params, "test_examples": 10,
         "original": {"chrf": original, "bleu": original / 2}}
    if fine_tuned is not None:
        m["fine_tuned"] = {"chrf": fine_tuned, "bleu": fine_tuned / 2}
    path = project / f"runs/{name}/test_metrics.json"
    path.parent.mkdir(parents=True)
    path.write_text(json.dumps(m))


def test_compare(project, run_script, capsys):
    for name in ("good", "better", "untrained", "not-run-yet"):
        experiment(project, name)
    experiment(project, "tuning", folder="sweep")
    metrics(project, "good", 20, 40)
    metrics(project, "better", 10, 50)
    metrics(project, "untrained", 30)
    metrics(project, "tuning", 1, 99)
    run_script("scripts/compare.py")

    rows = list(csv.DictReader((project / "runs/comparison.csv").open()))
    assert [r["name"] for r in rows] == ["better", "good", "untrained"]      # best first, no sweep runs
    assert rows[0] == {"name": "better", "model": "me/tiny", "params_millions": "1500", "test_examples": "10",
                       "original_chrf": "10", "fine_tuned_chrf": "50", "original_bleu": "5.0", "fine_tuned_bleu": "25.0"}
    assert rows[2]["fine_tuned_chrf"] == ""
    for chart in ("comparison.png", "size_vs_quality.png"):
        assert (project / "runs" / chart).read_bytes().startswith(b"\x89PNG")
    assert "better" in capsys.readouterr().out


def test_compare_with_no_results(project, run_script):
    experiment(project, "tiny")
    with pytest.raises(SystemExit, match="Run scripts/evaluate.py first"):
        run_script("scripts/compare.py")


# --- error_bars.py ---------------------------------------------------------------------

def predictions(name, right, total=20, which="test"):
    """A run whose fine-tuned model gets `right` of `total` answers right, and its original none."""
    write_jsonl(f"runs/{name}/{which}_predictions.jsonl",
                [{"reference": f"r{i}", "original": "no", "fine_tuned": f"r{i}" if i < right else "no"}
                 for i in range(total)])


def test_error_bars(project, run_script, capsys):
    predictions("strong", 18)
    predictions("weak", 4)
    result = run_script("scripts/error_bars.py", "runs")

    assert result["full"] == {"strong": 90, "strong (original)": 0, "weak": 20, "weak (original)": 0}
    text = (project / "runs/error_bars_test.txt").read_text()
    assert text in capsys.readouterr().out                  # everything printed is saved
    assert text.startswith("runs, test set: 20 examples, 2000 picks\n")
    assert "How often strong wins on the same pick:\n  vs strong (original): 100% -> really better" in text
    low, high = text.split("  strong: 90.0 (")[1].split(")")[0].split(" to ")
    assert float(low) < 90 < float(high) <= 100


def test_error_bars_says_when_models_are_tied(project, run_script):
    predictions("a", 10)
    predictions("b", 10)
    run_script("scripts/error_bars.py", "runs")
    assert "  vs b: 0% -> can't tell apart" in (project / "runs/error_bars_test.txt").read_text()


def test_error_bars_on_the_validation_set(project, run_script):
    predictions("a", 1, which="test")
    predictions("a", 5, total=5, which="validation")
    result = run_script("scripts/error_bars.py", "runs", "validation")
    assert result["full"]["a"] == 100
    assert (project / "runs/error_bars_validation.txt").exists()


def test_error_bars_is_the_same_every_time(project, run_script):
    predictions("a", 7)
    assert run_script("scripts/error_bars.py", "runs")["scores"] == run_script("scripts/error_bars.py", "runs")["scores"]


@pytest.mark.parametrize("percent, words", [(100, "really better"), (95, "really better"), (94.9, "can't tell apart")])
def test_verdict(project, run_script, percent, words):
    predictions("a", 5)
    assert run_script("scripts/error_bars.py", "runs")["verdict"](percent) == words


# --- plot_training.py ---------------------------------------------------------------------

def test_plot_training_uses_the_newest_checkpoint(project, run_script, capsys):
    for step, loss in ((90, 0.9), (1000, 0.25)):            # 1000 is newer, though "9" sorts after "1"
        path = project / f"runs/x/checkpoint-{step}/trainer_state.json"
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({"log_history": [
            {"epoch": 0.5, "loss": 1.0}, {"epoch": 1.0, "eval_loss": loss, "eval_mean_token_accuracy": 0.8}]}))
    run_script("scripts/plot_training.py", "runs/x")
    assert "epoch 1: validation loss 0.250, token accuracy 80.0%" in capsys.readouterr().out
    assert (project / "runs/x/loss.png").read_bytes().startswith(b"\x89PNG")


# --- merge_adapter.py -----------------------------------------------------------------------

def test_merge_adapter(project, run_script, fakes):
    experiment(project, "tiny")
    merged = fakes["peft"].PeftModel.from_pretrained.return_value.merge_and_unload.return_value
    merged.save_pretrained.side_effect = lambda path: path.mkdir(parents=True)
    cache = project / "cache"
    cache.mkdir()
    for name in ("tokenizer.json", "vocab.json", "model.safetensors"):
        (cache / name).write_text(name)
    fakes["huggingface_hub"].snapshot_download.return_value = str(cache)

    run_script("scripts/merge_adapter.py", "configs/experiments/tiny.yaml")
    assert fakes["peft"].PeftModel.from_pretrained.call_args.args[1] == "runs/tiny/adapter"
    # the tokenizer files that exist are copied, not the original weights
    assert {p.name for p in (project / "runs/tiny/merged").iterdir()} == {"tokenizer.json", "vocab.json"}


# --- compare_gradio_app.py --------------------------------------------------------------------

@pytest.fixture
def app(project, run_script):
    """Load the app without starting it: `a` is trained, `b` isn't."""
    experiment(project, "a", "me/model-a")
    experiment(project, "b", "me/model-b")
    (project / "runs/a/adapter").mkdir(parents=True)
    return types.SimpleNamespace(**run_script("scripts/compare_gradio_app.py", name="app"))


def test_app_lists_the_models(app):
    assert {label: model for label, (model, _) in app.MODELS.items()} == {
        "me/model-a  (original)": "me/model-a", "a  (fine-tuned)": "me/model-a", "me/model-b  (original)": "me/model-b"}
    assert (app.default_left, app.default_right) == ("me/model-a  (original)", "a  (fine-tuned)")


def test_app_with_nothing_trained(project, run_script):
    experiment(project, "a", "me/model-a")
    experiment(project, "b", "me/model-b")
    result = run_script("scripts/compare_gradio_app.py", name="app")
    assert (result["default_left"], result["default_right"]) == ("me/model-a  (original)", "me/model-b  (original)")


def test_app_prompts(app, fakes):
    from awa_model.format import FEW_SHOT, make_prompt
    tokenizer = fakes["transformers"].AutoTokenizer.from_pretrained.return_value
    tokenizer.decode.return_value = "  an answer\nBash: more"
    assert app.explain_both("me/model-a  (original)", "a  (fine-tuned)", "ls") == ("an answer", "an answer")
    assert [call.args[0] for call in tokenizer.call_args_list] == [FEW_SHOT + make_prompt("ls"), make_prompt("ls")]


def test_app_loads_each_model_once(app, fakes):
    fakes["transformers"].AutoTokenizer.from_pretrained.return_value.decode.return_value = ""
    assert app.explain("a  (fine-tuned)", "ls") == "(no answer)"
    app.explain("a  (fine-tuned)", "pwd")
    fakes["transformers"].AutoModelForCausalLM.from_pretrained.assert_called_once()


def test_app_empty_command_and_broken_model(app, fakes):
    assert app.explain("a  (fine-tuned)", "  ") == ""
    fakes["transformers"].AutoTokenizer.from_pretrained.side_effect = OSError("no such model")
    assert app.explain("a  (fine-tuned)", "ls") == "Couldn't load this model: no such model"


# --- run_all.sh --------------------------------------------------------------------------------

@pytest.fixture
def run_all(project):
    """Run the real run_all.sh with a fake `python`, which writes down what it was asked to do.
    Training or evaluating a config whose name contains "bad" fails."""
    bin_dir = project / "bin"
    bin_dir.mkdir()
    fake = bin_dir / "python"
    fake.write_text(f"""#!/bin/sh
case "$1" in
  -c) case "$2" in *yaml*) sed -n 's/^output_dir: //p' "$3";; *) exit ${{NO_PACKAGES:-0}};; esac;;
  *)  echo "$(basename "$1" .py) $(basename "$2" .yaml) gpu=$CUDA_VISIBLE_DEVICES" | tee -a '{project}/calls'
      case "$1 $2" in *${{FAIL_ON:-nothing}}*bad*) exit 1;; esac;;
esac
exit 0
""")
    fake.chmod(0o755)

    def run(*args, **env):
        result = subprocess.run(["bash", str(ROOT / "scripts/run_all.sh"), *args], cwd=project, text=True,
                                capture_output=True, env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", **env})
        calls = project / "calls"
        return result, calls.read_text().splitlines() if calls.exists() else []
    return run


needs_bash = pytest.mark.skipif(not shutil.which("bash"), reason="bash isn't installed")


@needs_bash
def test_run_all_trains_evaluates_then_compares(project, run_all):
    experiment(project, "a")
    experiment(project, "b")
    _, calls = run_all(GPU="3")
    assert calls == ["finetune a gpu=3", "evaluate a gpu=3", "finetune b gpu=3", "evaluate b gpu=3", "compare  gpu=3"]
    assert (project / "runs/a/train.log").read_text() == "finetune a gpu=3\n"


@needs_bash
def test_run_all_skips_finished_work(project, run_all):
    experiment(project, "trained")
    experiment(project, "done")
    for name in ("trained", "done"):
        (project / f"runs/{name}/adapter").mkdir(parents=True)
    (project / "runs/done/test_metrics.json").write_text('{"fine_tuned": {}}')
    (project / "runs/trained/test_metrics.json").write_text('{"original": {}}')      # scored before training
    _, calls = run_all()
    assert calls == ["evaluate trained gpu=0", "compare  gpu=0"]


@needs_bash
@pytest.mark.parametrize("step, done", [("finetune", []), ("evaluate", ["finetune bad gpu=0"])])
def test_run_all_goes_on_after_a_failure(project, run_all, step, done):
    experiment(project, "bad")
    experiment(project, "good")
    result, calls = run_all(FAIL_ON=step)
    assert calls == [*done, f"{step} bad gpu=0", "finetune good gpu=0", "evaluate good gpu=0", "compare  gpu=0"]
    assert "Failed: configs/experiments/bad.yaml" in result.stdout


@needs_bash
def test_run_all_only_the_configs_given(project, run_all):
    experiment(project, "a")
    sweep = experiment(project, "s", folder="sweep").relative_to(project)
    _, calls = run_all(str(sweep))
    assert calls == ["finetune s gpu=0", "evaluate s gpu=0", "compare  gpu=0"]


@needs_bash
def test_run_all_without_the_packages(project, run_all):
    experiment(project, "a")
    result, calls = run_all(NO_PACKAGES="1")
    assert (result.returncode, calls) == (1, [])
    assert "pip install sacrebleu matplotlib" in result.stdout


# --- the real sacrebleu ---------------------------------------------------------------------------

def test_error_bars_shortcut_matches_the_real_sacrebleu(project, run_script, fakes, monkeypatch):
    """error_bars.py uses two private sacrebleu functions to be fast. Check, with the real
    package, that they still give the same score as the public one."""
    for name in ("sacrebleu", "sacrebleu.metrics"):
        monkeypatch.delitem(sys.modules, name)
    sacrebleu = pytest.importorskip("sacrebleu")
    rows = [("list all files", "list the files"), ("remove a folder", "delete the folder"), ("x", "print x")]
    write_jsonl("runs/a/test_predictions.jsonl",
                [{"fine_tuned": a, "original": "?", "reference": r} for a, r in rows])
    result = run_script("scripts/error_bars.py", "runs")
    expected = sacrebleu.corpus_chrf([a for a, _ in rows], [[r for _, r in rows]]).score
    assert result["full"]["a"] == pytest.approx(expected)
