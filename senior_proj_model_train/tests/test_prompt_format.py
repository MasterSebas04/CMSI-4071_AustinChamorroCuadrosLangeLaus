"""The prompt format must be the same everywhere, or the model gets text it never trained on."""

import re

from conftest import ROOT


def test_make_prompt():
    from awa_model.format import make_prompt
    assert make_prompt("ls -la") == "Bash: ls -la\nEnglish:"


def test_commands_are_not_changed():
    from awa_model.format import make_prompt
    command = "awk '{print $1}' \"a b\" | sort\\n {x}"
    assert make_prompt(command) == f"Bash: {command}\nEnglish:"


def test_few_shot_examples_use_the_same_format():
    from awa_model.format import FEW_SHOT, make_prompt
    instruction, *examples, end = FEW_SHOT.split("\n\n")
    assert "one plain English sentence" in instruction
    assert end == ""                                    # the real prompt starts a new block
    assert len(examples) == 3
    for example in examples:
        command = re.match(r"Bash: (.*)\n", example)[1]
        assert example.startswith(make_prompt(command) + " ")


def test_rust_client_uses_the_same_prompt():
    rust = (ROOT.parent / "awa-client/src/main.rs").read_text()
    template = re.search(r'let prompt = format!\("(.*)"\);', rust)[1]
    from awa_model.format import make_prompt
    assert template.replace("\\n", "\n") == make_prompt("{cmd}")


def test_modelfile_adds_nothing_to_the_prompt():
    modelfile = (ROOT / "ollama/Modelfile").read_text()
    assert 'TEMPLATE "{{ .Prompt }}"' in modelfile
    assert "\nFROM ./awa-explain.gguf\n" in modelfile
    assert "PARAMETER temperature 0\n" in modelfile     # same answer every time
