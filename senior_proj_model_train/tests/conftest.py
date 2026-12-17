"""Shared setup for the tests. Run from senior_proj_model_train/:  pytest

The code under test trains and loads real models on a GPU. Here the packages that do that
(torch, transformers, peft, trl, ...) are replaced by fakes which record how they were
called, so the tests check our code and not theirs.
"""

import contextlib
import json
import sys
import types
from pathlib import Path
from unittest.mock import MagicMock

import pytest

ROOT = Path(__file__).resolve().parent.parent          # senior_proj_model_train/
sys.path.insert(0, str(ROOT / "src"))                  # so `pip install -e .` isn't needed


class FakeCHRF:
    """Stands in for sacrebleu's chrF: the percent of answers that match exactly. Same two
    steps as the real one (countable statistics, then a score from their sum)."""

    def _extract_corpus_statistics(self, answers, references):
        return [[int(a == r), 1] for a, r in zip(answers, references[0], strict=True)]

    def _compute_score_from_stats(self, stats):
        return types.SimpleNamespace(score=100 * stats[0] / stats[1])


def corpus_score(answers, references):
    stats = FakeCHRF()._extract_corpus_statistics(answers, references)
    return types.SimpleNamespace(score=100 * sum(s[0] for s in stats) / len(stats))


@pytest.fixture(autouse=True)
def fakes(monkeypatch):
    """Put the fakes in place of the big packages. Returns them by name."""
    made = {name: MagicMock(name=name) for name in
            ("torch", "transformers", "peft", "trl", "datasets", "gradio", "huggingface_hub", "sacrebleu")}
    made["torch"].no_grad = contextlib.nullcontext
    made["sacrebleu"].corpus_chrf = corpus_score
    made["sacrebleu"].corpus_bleu = corpus_score
    made["sacrebleu.metrics"] = types.SimpleNamespace(CHRF=FakeCHRF)
    for name, module in made.items():
        monkeypatch.setitem(sys.modules, name, module)
    for name in [n for n in sys.modules if n.startswith("awa_model")]:
        monkeypatch.delitem(sys.modules, name)          # import our code again, with these fakes
    return made


@pytest.fixture
def project(tmp_path, monkeypatch):
    """An empty stand-in for senior_proj_model_train/, with the real defaults.yaml. The test
    runs inside it, so nothing is written to the real runs/ or data/."""
    (tmp_path / "configs/experiments").mkdir(parents=True)
    (tmp_path / "configs/defaults.yaml").write_text((ROOT / "configs/defaults.yaml").read_text())
    (tmp_path / "scripts").mkdir()
    monkeypatch.chdir(tmp_path)
    return tmp_path


@pytest.fixture
def run_script(project, monkeypatch):
    """run_script("scripts/compare.py", "arg") runs a real script as if it were in `project`.
    Returns the script's variables."""
    def run(path, *args, name="__main__"):
        monkeypatch.setattr(sys, "argv", [path, *map(str, args)])
        code = compile((ROOT / path).read_text(), str(ROOT / path), "exec")
        variables = {"__name__": name, "__file__": str(project / path)}
        exec(code, variables)
        return variables
    return run


def write_jsonl(path, rows):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row) + "\n" for row in rows))
    return path
