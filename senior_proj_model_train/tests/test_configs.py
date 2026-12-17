"""Every experiment file in configs/ must load, so a typo shows up here and not hours into a run."""

import pytest
import yaml

from conftest import ROOT

CONFIGS = sorted(p.relative_to(ROOT) for p in (ROOT / "configs").glob("*/*.yaml"))
ACTIVE = [p for p in CONFIGS if p.parent.name != "archive"]


@pytest.fixture(autouse=True)
def in_root(monkeypatch):
    monkeypatch.chdir(ROOT)


def load(path):
    from awa_model.train import load_config
    return load_config(path)


def test_there_are_configs():
    assert len(CONFIGS) > 10


@pytest.mark.parametrize("path", CONFIGS, ids=str)
def test_config_is_complete(path):
    config = load(path)
    for key in ("name", "model", "output_dir"):
        assert isinstance(config[key], str) and config[key]
    assert config["model"].count("/") == 1                       # Hugging Face "owner/model"
    assert config["output_dir"].startswith("runs/")
    # only settings that exist in defaults.yaml: a misspelled one would be ignored silently
    defaults = yaml.safe_load((ROOT / "configs/defaults.yaml").read_text())
    assert set(config) == {"name", "model", "output_dir", *defaults}
    for section in defaults:
        assert set(config[section]) == set(defaults[section])


@pytest.mark.parametrize("path", CONFIGS, ids=str)
def test_numbers_are_numbers(path):
    """YAML reads 2e-4 (no dot) as text, which would only fail once training starts."""
    config = load(path)
    for section in ("lora", "training"):
        for key, value in config[section].items():
            assert isinstance(value, (int, float)), f"{section}.{key} is {value!r}"
    assert 0 < config["training"]["learning_rate"] < 0.01


def test_no_two_configs_share_an_output_folder():
    folders = [load(p)["output_dir"] for p in CONFIGS]
    assert len(set(folders)) == len(folders)


def test_active_configs_can_be_trained():
    """train() refuses load_in_4bit."""
    assert not [p for p in ACTIVE if load(p)["lora"]["load_in_4bit"]]


@pytest.mark.parametrize("path", [p for p in CONFIGS if p.parent.name == "sweep"], ids=str)
def test_sweep_changes_exactly_one_setting(path):
    """Otherwise the sweep can't tell which setting made the difference."""
    sweep, base = load(path), load("configs/experiments/qwen2.5-coder-1.5b-lora.yaml")
    assert sweep["model"] == base["model"]
    assert sweep["data"] == base["data"] and sweep["lora"] == base["lora"]
    changed = [k for k in base["training"] if sweep["training"][k] != base["training"][k]]
    assert len(changed) == 1
