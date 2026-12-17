"""src/awa_model/train.py and scripts/finetune.py"""

import json

import pytest
import yaml

from conftest import write_jsonl

EXPERIMENT = "name: tiny\nmodel: me/tiny\noutput_dir: runs/tiny\n"


@pytest.fixture
def config_file(project):
    path = project / "configs/experiments/tiny.yaml"
    path.write_text(EXPERIMENT)
    return path


@pytest.fixture
def config(config_file):
    from awa_model.train import load_config
    return load_config(config_file)


@pytest.fixture
def trainer(config, fakes):
    """Make the data files exist; returns the fake SFTTrainer object."""
    for split in ("train", "validation"):
        write_jsonl(config["data"][split], [{"prompt": "p", "completion": "c"}])
    trainer = fakes["trl"].SFTTrainer.return_value
    trainer.evaluate.return_value = {"eval_loss": 0.5}
    return trainer


# --- load_config -----------------------------------------------------------------

def test_defaults_fill_in_the_rest(config, project):
    defaults = yaml.safe_load((project / "configs/defaults.yaml").read_text())
    assert config == {**defaults, "name": "tiny", "model": "me/tiny", "output_dir": "runs/tiny"}


def test_experiment_overrides_only_what_it_lists(config_file):
    from awa_model.train import load_config
    config_file.write_text(EXPERIMENT + "training:\n  epochs: 9\nextra:\n  new: 1\n")
    config = load_config(config_file)
    assert config["training"]["epochs"] == 9
    assert config["training"]["batch_size"] == 8            # still the default
    assert config["extra"] == {"new": 1}


# --- load_data ---------------------------------------------------------------------

def test_load_data_reads_both_files(config, trainer, fakes):
    from awa_model.train import load_data
    fakes["datasets"].load_dataset.side_effect = lambda kind, data_files, split: (kind, data_files, split)
    assert load_data(config) == (("json", config["data"]["train"], "train"),
                                 ("json", config["data"]["validation"], "train"))


@pytest.mark.parametrize("missing", ["train", "validation"])
def test_missing_data_says_which_file(config, trainer, project, missing):
    from awa_model.train import load_data
    (project / config["data"][missing]).unlink()
    with pytest.raises(FileNotFoundError, match=config["data"][missing]):
        load_data(config)


# --- train -------------------------------------------------------------------------

def test_settings_reach_the_trainer(config, trainer, fakes):
    from awa_model.train import train
    config["lora"].update(rank=4, alpha=8, dropout=0.1)
    config["training"].update(epochs=2, learning_rate=0.001, batch_size=3, max_seq_length=99, seed=7)
    train(config)

    lora = fakes["peft"].LoraConfig.call_args.kwargs
    assert (lora["r"], lora["lora_alpha"], lora["lora_dropout"]) == (4, 8, 0.1)
    args = fakes["trl"].SFTConfig.call_args.kwargs
    assert (args["num_train_epochs"], args["learning_rate"], args["per_device_train_batch_size"],
            args["max_length"], args["seed"]) == (2, 0.001, 3, 99, 7)
    assert args["output_dir"] == "runs/tiny"
    fakes["transformers"].AutoModelForCausalLM.from_pretrained.assert_called_once_with("me/tiny")


def test_trains_then_saves(config, trainer, project):
    from awa_model.train import train
    train(config)
    assert [call[0] for call in trainer.method_calls] == ["train", "save_model", "evaluate"]
    trainer.save_model.assert_called_once_with("runs/tiny/adapter")
    out = project / "runs/tiny"
    assert json.loads((out / "metrics.json").read_text()) == {"eval_loss": 0.5}
    assert yaml.safe_load((out / "config.yaml").read_text()) == config


def test_missing_data_stops_before_the_model_download(config, fakes):
    from awa_model.train import train
    with pytest.raises(FileNotFoundError):
        train(config)
    fakes["transformers"].AutoModelForCausalLM.from_pretrained.assert_not_called()


def test_4bit_is_refused(config, trainer):
    from awa_model.train import train
    config["lora"]["load_in_4bit"] = True
    with pytest.raises(NotImplementedError, match="4bit"):
        train(config)


def test_finetune_script(config_file, trainer, run_script):
    run_script("scripts/finetune.py", config_file)
    trainer.train.assert_called_once()


def test_finetune_script_needs_a_config(run_script):
    with pytest.raises(SystemExit) as stop:
        run_script("scripts/finetune.py")
    assert stop.value.code == 2
