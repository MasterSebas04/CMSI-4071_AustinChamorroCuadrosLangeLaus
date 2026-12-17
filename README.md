# AWA: Autocomplete without Amnesia

A local command-line assistant for zsh. It suggests commands as you type and explains them using a small language model that runs on your own computer.

CMSI 4071 Senior Project, Loyola Marymount University

## Project documents

- [Project proposal](https://docs.google.com/document/d/1DdVG6Nq5oLvHZQkKfvqsGj2Lfgsj404M66AkqcvLGTo/edit?usp=sharing)
- [Project proposal slides](https://docs.google.com/presentation/d/1LLJrP2mADi2s2IKxkOYhl3-_dIX9ceTtPm_XuVGCuYU/edit?usp=sharing)
- [Software Requirements Specification](documents/Updated_AWA%20Software%20Requirements%20Specification%20%28SRS%29.pdf)
- [Software Development Plan](documents/AWA%20Software%20Development%20Plan%20%28SDP%29.pdf)
- [Software Design Description](documents/Architecture%20Report%20SDD%20.pdf)


**AWA is still in development.** This README covers what runs today on the `awa-explain` branch.

## Project overview

| Feature | What it does |
|---|---|
| Command explanations | Explains the command on your line, using built-in answers, saved answers or the local model through the Rust client |
| Destructive command warnings | Adds `!! DESTRUCTIVE !!` to explanations of commands that match a list of rules |
| Ghost text suggestions | Shows dimmed suggestions from manual pages, your history and three built-in examples |
| Command history | Saves the commands you run in a database on your computer |
| Keystroke logger (optional) | Records what you type at the prompt, as a separate tool |
| Model training | Builds the dataset and fine-tunes a model |

Example: type a command, then press `Ctrl` + `X` followed by `e`.

```text
% tar -czf backup.tar.gz src/
# create a compressed archive "backup.tar.gz" from the directory src   [model 0.3s]
```

## Prerequisites

### Tools for using AWA

| Tool | Notes |
|---|---|
| zsh 5.8 or later | Included with macOS. Check with `zsh --version`. Bash is not supported. |
| SQLite 3.38 or later | Check with `sqlite3 --version`. The version in Ubuntu 22.04 (3.37) is too old. |
| [Rust](https://rustup.rs) 1.88 or later | Builds the AWA client, which is required for model explanations. Tested with 1.100.1; version 1.88.0 also builds it. |
| C build tools | Xcode Command Line Tools on macOS, or `build-essential` on Linux |
| Git and Git LFS | Download the code and the model |
| [Ollama](https://ollama.com) | Runs the model. Tested with version 0.40.19. |
| [Homebrew](https://brew.sh) (macOS) | Used below to install Git LFS and Ollama |

Training a model has extra requirements. You do not need them to use AWA.

### Disk space and model

- Allow about **6 GB** of free disk space: about 3.1 GB for the downloaded project, 1.5 GB for Ollama's copy of the model and 1.4 GB for Rust and the client build.
- The model is `senior_proj_model_train/ollama/awa-explain.gguf` (1.65 GB). Git LFS downloads it with the code.
- You need an internet connection to install. Explanations are generated on your computer.

## Build and install

Installing means downloading the code and model, building the Rust client, loading the model into Ollama and loading the zsh plugins. Follow all six steps in order.

### 1. Install the tools

**macOS** (run from any folder). First install Apple's developer tools:

```sh
xcode-select --install
```

If it says they are already installed, continue. Otherwise, wait for the installation to finish. Then run:

```sh
brew install git-lfs ollama
git lfs install
```

**Ubuntu or Debian**:

```sh
sudo apt update
sudo apt install -y zsh git git-lfs sqlite3 curl build-essential man-db bsdextrautils
curl -fsSL https://ollama.com/install.sh | sh
git lfs install
```

If zsh is not your shell, run `chsh -s "$(command -v zsh)"`, then log out and back in.

**All systems.** Install Rust, and press `Enter` when asked to choose the standard installation:

```sh
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source "$HOME/.cargo/env"
```

If you already installed Rust this way, run `rustup update stable` instead. `rustc --version` must show 1.88 or later.

### 2. Download AWA

```sh
git clone -b awa-explain https://github.com/MasterSebas04/CMSI-4071_AustinChamorroCuadrosLangeLaus.git awa
```

The download takes a few minutes. Check that the model arrived:

```sh
cd ~
ls -lh ~/awa/senior_proj_model_train/ollama/awa-explain.gguf
```

The size should be about `1.5G`. If it is only about 135 bytes, run:

```sh
cd ~/awa
git lfs pull
```

### 3. Install the AWA client

`awa-client` is the Rust program that sends explanation requests to the model. AWA needs it. From the project folder:

```sh
cd ~/awa
cargo install --path awa-client --locked
```

This builds the program and installs it in `~/.cargo/bin`. Check that your shell can find it:

```sh
command -v awa-client
```

It should print a path ending in `.cargo/bin/awa-client`.

**After every update** (`git pull`), run the `cargo install` command again so the installed client matches the code.

### 4. Start Ollama

**macOS.** This starts Ollama now and at every login:

```sh
brew services start ollama
```

To avoid a background service, run `ollama serve` instead and leave that terminal open.

**Linux** (untested). The installer normally starts Ollama for you. If it did not, run `ollama serve` and leave that terminal open.

### 5. Load the model

```sh
cd ~/awa/senior_proj_model_train/ollama
ollama create awa-explain -f Modelfile
```

It should end with `success`. Running `ollama list` should now show `awa-explain`.

Check that the client can reach the model:

```sh
awa-client explain 'du -sh * | sort -h'
```

Example output:

```text
List each file or directory in the current directory prefixed with its human readable filesize and sorted from smallest to largest
```

### 6. Load the plugins

**To try AWA in the current terminal only:**

```sh
cd ~/awa
source "AWA code/awa-history.plugin.zsh"
source "AWA code/awa-explain.plugin.zsh"
source "AWA code/awa-diagnostics.plugin.zsh"
source "AWA code/async-ghost.plugin.zsh"
```

**To load AWA in every new terminal,** run this once. It adds AWA to the end of `~/.zshrc`:

```sh
cat >> ~/.zshrc <<'EOF'

# >>> AWA >>>
source "$HOME/awa/AWA code/awa-history.plugin.zsh"
source "$HOME/awa/AWA code/awa-explain.plugin.zsh"
source "$HOME/awa/AWA code/awa-diagnostics.plugin.zsh"
source "$HOME/awa/AWA code/async-ghost.plugin.zsh"
# <<< AWA <<<
EOF
```

Then restart your shell:

```sh
exec zsh
```

Keep the order shown. To avoid the hidden error messages, leave out the `async-ghost` line. Explanations and history still work without it.

When ghost text loads, you will see:

```text
async-ghost: loaded. Type a couple of chars and wait ~0.4s.
```

## Start and use AWA

This is the standard way to run AWA: use your normal zsh terminal with the plugins loaded. The plugins handle history, built-in answers and warnings. When a new explanation is needed, they call `awa-client`, which asks the model. You do not start the client yourself.

### Check that it works

1. Type `pwd`, but do not press `Enter`. Press `Ctrl` + `X`, then `e`.

   ```text
   % pwd
   # print the full path of the directory you are in   [rule 0.0s]
   ```

2. Press `Ctrl` + `U` to clear the line. Then check the model:

   ```sh
   awa-explain 'du -sh * | sort -h'
   ```

   Example output:

   ```text
   List each file or directory in the current directory prefixed with its human readable filesize and sorted from smallest to largest   [model 0.4s]
   ```

### Quick reference

| To do this | Use |
|---|---|
| Explain the command on your line | `Ctrl` + `X`, then `e` |
| Explain a command you pass in | `awa-explain 'command'` |
| Accept a ghost text suggestion | `→` (Right arrow) |
| Show recent commands | `awa-history 20` |
| Limit how many commands are kept | `awa-history-max 500` |
| Delete saved commands and explanations | `awa-clear` |
| See how much CPU, memory, GPU and storage AWA uses | `awa-diagnostics` |

### Explain a command

Type a command and press `Ctrl` + `X`, then `e`. The command does not run. The label after the answer shows where it came from:

| Label | Source |
|---|---|
| `rule` | A built-in answer for `pwd`, `ls`, `ls -la`, `cd`, `cd ..`, `clear`, `whoami`, `date`, `git status` or `git log` |
| `saved` | An earlier model answer, stored by the history plugin |
| `model` | A new answer from the local model, through `awa-client` |

- Answers are one line long.
- The terminal waits while the model answers, for up to 30 seconds. On the test Mac, answers usually took under half a second once the model was loaded.
- The first answer after a break can take a couple of seconds while the model loads.
- Running `awa-client explain` yourself is only for checking the setup. It shows no destructive warning, uses no built-in or saved answers and saves nothing.

### Destructive command warnings

```text
% rm -rf build
!! DESTRUCTIVE !! # Recursively removes 'build' folder.   [model 0.3s]
```

The warning rules cover forms of `rm -rf` and `rm -r`, `dd if=`, `mkfs`, writing to `/dev/sd*`, `chmod -R 777`, `git reset --hard`, forced `git push`, `shutdown`, `reboot`, `-delete`, fork bombs, `shred`, `wipefs` and `kill -9 -1`.

A warning appears only when you ask for an explanation. **It does not stop a command from running.**

### Ghost text suggestions

Type at least two characters and pause for about half a second. Press `→` to accept. Accepting does not run the command. These suggestions do not use the model yet.

AWA shows the first match from these sources:

**1. Manual page flags.** After typing `ls -`, the `@` appears dimmed:

```text
% ls -@
# Display extended attribute keys and sizes in long (-l) output.
```

**2. Your history.** After running `echo hello` once, type `echo h`:

```text
% echo hello
# from your history
```

**3. Built-in examples** (`ls -la`, `ls -lh` and `ls -la ~/Downloads`). Type `ls -l`:

```text
% ls -la
# long listing, including hidden files
```

Suggestions depend on your system, history and current folder. To explain a suggestion while it is showing, press `Ctrl` + `X`, then `e`. The part in `{ }` is the suggested text:

```text
% ls -la
# long listing, including hidden files
ls -l{a}
# list every file here, including hidden ones, with details   [rule 0.0s]
```

### History and privacy

```text
% awa-history
ran_at               code  command
-------------------  ----  --------------------------------
2026-11-30 18:53:20  0     echo hello
2026-11-30 18:53:47  0     awa-explain 'du -sh * | sort -h'
2026-11-30 18:54:00        awa-history
```

- Commands and explanations are stored in `~/.local/share/awa/awa.db`.
- Commands that start with a space are not saved to history. However, asking for a model explanation saves that command and its answer.
- AWA keeps the newest 1000 commands unless you change the limit with `awa-history-max`.
- `awa-clear` asks for confirmation, then deletes saved commands and explanations.

### See AWA's impact on your computer

`awa-diagnostics` asks the model a fixed set of commands and shows what AWA uses while idle and while answering. It usually takes under 10 seconds and saves no explanations. Example from a 16-thread Linux (WSL) computer without a GPU:

```text
                     Idle             Idle             Answering
                     (model unloaded) (model loaded)
CPU                  0.0%             0.0%             50.3% (8.0 of 16 threads)
Memory               43 MB            1.8 GB           1.8 GB
GPU                  none available to Ollama: the model runs on the CPU

Speed: 0.7s per answer, 3.8s for the first one (loads the model)
```

- A storage breakdown follows, with a total for the model, Ollama, `awa-client` and your saved data. The downloaded project folder is not included.
- CPU and memory count only AWA's processes (Ollama, its model process and `awa-client`), so other programs are not included. CPU is a share of the whole computer.
- "Model unloaded" is the Ollama server on its own. Ollama unloads the model after 5 minutes without questions, unless you changed that.
- GPU use is for the whole GPU, so other programs do count there.
- The small cost of the zsh plugins themselves, such as looking up ghost text as you type, is not included.

### Optional keystroke logger


Do not load it together with ghost text: depending on the order, one of the two stops working. To use it alone, first start a shell without your usual settings:

```sh
zsh -f
```

Then load the logger:

```sh
source "$HOME/awa/AWA code/keycatch.plugin.zsh"
```

Use `keycatch-off` and `keycatch-on` to pause and resume. Type `exit` to leave that shell.

## Settings

There is no settings file yet. To change a setting, add an `export` line to `~/.zshrc` **above** the AWA lines. The plugin passes `AWA_MODEL` and `AWA_OLLAMA_URL` on to `awa-client`.

| Variable | Default | Purpose |
|---|---|---|
| `AWA_MODEL` | `awa-explain` | Ollama model used for explanations |
| `AWA_OLLAMA_URL` | `http://127.0.0.1:11434` | Address of Ollama |
| `AWA_DIR` | `~/.local/share/awa` | Folder for the database |
| `KEYCATCH_LOG` | `~/.local/state/keycatch.log` | Keystroke log file |

## Stop and uninstall

### Stop using AWA

There is no `awa off` command yet.

- To open a shell without AWA, run `zsh -f`. This skips all your usual shell settings.
- To turn AWA off in new terminals, remove its lines from `~/.zshrc` (step 2 below).
- To stop Ollama on macOS, run `brew services stop ollama`. On Linux, run `sudo systemctl stop ollama`. If you started it with `ollama serve`, press `Ctrl` + `C` in that terminal.

### Uninstall

1. While Ollama is running, remove the model from it:

   ```sh
   ollama rm awa-explain
   ```

2. Remove AWA from your shell settings. A backup is saved as `~/.zshrc.bak`.

   ```sh
   sed -i.bak '/# >>> AWA >>>/,/# <<< AWA <<</d' ~/.zshrc
   ```

3. Remove the AWA client:

   ```sh
   cargo uninstall awa-client
   ```

4. Stop Ollama as described above.

5. **Optional.** Permanently delete your history, explanations, suggestion cache and keystroke log:

   ```sh
   rm -rf ~/.local/share/awa ~/.cache/async-ghost
   rm -f ~/.local/state/keycatch.log
   ```

6. Delete the downloaded project. Check first that it holds no work you want to keep.

   ```sh
   rm -rf ~/awa
   ```

7. Close your terminal and open a new one.

Ollama, Git LFS and Rust stay installed. If nothing else uses them, you can remove Rust with `rustup self uninstall` and, on macOS, the others with `brew uninstall ollama git-lfs`.

## Troubleshooting

| Problem | What to try |
|---|---|
| `awa-client is not installed` | Repeat installation step 3, then open a new terminal. If `command -v awa-client` prints nothing, run `source "$HOME/.cargo/env"`. |
| Building the client fails with `1.88` or `edition2024` in the message | Run `rustup update stable`, then repeat step 3. |
| Building the client fails because a linker or `cc` is missing | Install the C build tools in step 1. |
| `no answer: is Ollama running` | Run `brew services start ollama`. Check that `ollama list` shows `awa-explain`; if not, repeat installation step 5. To see the underlying error, run `awa-client explain 'ls'`: `Connect error` means Ollama is not reachable, and `404` usually means the model is not loaded. |
| Git cannot read the repository | Check that your GitHub account has access and that you are signed in. |
| `ollama create` fails, or the model file is tiny | Run `git lfs install`, then `git lfs pull` from the project folder. |
| `Ctrl` + `X`, `e` does nothing | Run `bindkey '^Xe'`. It should show `_awa_explain_widget`. Move the AWA lines to the end of `~/.zshrc`. |
| No ghost text | Type at least two characters and pause. If you load the keystroke logger after ghost text, ghost text stops. |
| Errors such as `command not found` do not appear | This is a known issue. |
| History is not saved | Check that `sqlite3 --version` is 3.38 or later. |
| Installing training packages fails | Use Python 3.11 to 3.14. On a Mac, use macOS 14 or later on Apple Silicon. |
| `python3` changed version after installing Ollama | Homebrew may add a newer Python. To switch back, for example from 3.15 to 3.14: `brew unlink python@3.15`, then `brew unlink python@3.14 && brew link python@3.14`. |


## Support

Who to contact: 
- Diego Cuadros (dcuadros@lion.lmu.edu)
- Jason Chamorro (jchamor1@lion.lmu.edu)
- Quinn Austin (qaustin@lion.lmu.edu)
- Sebastian Lange (slange3@lion.lmu.edu)
- Nicolas Laus (nlaus@lion.lmu.edu)


## Tests

Run everything from the project folder:

```sh
./run_tests.sh
```

Or only some parts, for example `./run_tests.sh zsh rust`. None of the tests need Ollama, the model or a GPU, and they never touch your real AWA history.

| Part | Where | Needs |
|---|---|---|
| `zsh` | `AWA code/tests/` | zsh and sqlite3. For one file: `zsh "AWA code/tests/run.zsh" explain` |
| `rust` | `awa-client/tests/` | Rust |
| `python` | `senior_proj_model_train/tests/` | In a virtual environment (`python3 -m venv .venv && source .venv/bin/activate`): `pip install -r senior_proj_model_train/requirements-test.txt` |
| `website` | `website/tests/` | Node 20 or later |

A part whose tools are missing is skipped, and the summary at the end says so. "Known bugs" (zsh) and "xfailed" (Python) are tests for bugs that aren't fixed yet, and don't count as failures.

`test_suggestions.zsh` and `test_terminal.zsh` expect Linux: on macOS many of their checks fail, because its manual pages are worded differently and its terminals behave differently. `test_flags.zsh` and `test_ghost.zsh` test the same features on both.

## How it works

```text
zsh plugins ──> SQLite database on your computer
     │
     └──> awa-client (Rust) ──> Ollama ──> awa-explain model
```

Everything in this diagram runs on your computer.

| Folder | Contents |
|---|---|
| `AWA code/` | zsh plugins and the database layout |
| `awa-client/` | Rust client that asks the model for explanations |
| `senior_proj_model_train/` | Dataset building, training, comparison app and the included model |
| `documents/` | Proposal, requirements, development plan and design |
| `biweekly_reports/` | Progress reports |
| `homework/` | Course assignments and feedback |

The Rust client handles model-backed explanations. The zsh plugins provide ghost text suggestions, command history, and rule-based warnings. Future implementations will include autocomplete requests, folder context, safety rules and manual pages. 
