# AWA: Autocomplete without Amnesia


A local command-line assistant for zsh. It suggests commands as you type and explains them using small language models that run on your own computer.


CMSI 4071 Senior Project, Loyola Marymount University


## Project documents


- [Project proposal](https://docs.google.com/document/d/1DdVG6Nq5oLvHZQkKfvqsGj2Lfgsj404M66AkqcvLGTo/edit?usp=sharing)
- [Project proposal slides](https://docs.google.com/presentation/d/1LLJrP2mADi2s2IKxkOYhl3-_dIX9ceTtPm_XuVGCuYU/edit?usp=sharing)
- [Software Requirements Specification](documents/FINAL_SRS_AWA_Software_Requirements_Specification.pdf)
- [Software Development Plan](documents/FINAL_AWA_Software_Development_Plan_(SDP).pdf)
- [Software Design Description](documents/FINAL%20AWA_Software_Design_Description_SDD.pdf)




## Project overview


| Feature | What it does |
|---|---|
| Command explanations | Explains the command on your line in one sentence, using built-in answers, saved answers or the local model |
| Destructive command check | Before a dangerous command such as `rm -rf` runs, shows what it does and asks `Run it? [y/N]` |
| Ghost text suggestions | Shows dimmed suggestions as you type, from manual pages, your history and a small local model |
| Flag hints and symbol tips | Teaches useful flags you haven't used yet, and explains symbols such as `\|`, `&&` and `>` |
| Command history | Saves the commands you run in a database on your computer, and imports your existing zsh history once |
| Keystroke log | Records what you type at the prompt to a local file. On by default; turn it off with `keycatch-off` |
| Diagnostics | Shows how much CPU, memory, GPU and storage AWA uses |
| Model training | Builds the dataset and fine-tunes the explanation model (not needed to use AWA) |


Example: type a command, then press `Ctrl` + `X` followed by `e`.


```text
% tar -czf backup.tar.gz src/
# create a compressed archive "backup.tar.gz" from the directory src   [model awa-explain 0.3s]
```


## Prerequisites


| Tool | Notes |
|---|---|
| zsh 5.8 or later | Included with macOS. Check with `zsh --version`. Bash is not supported. |
| SQLite 3.38 or later | Included with macOS. Check with `sqlite3 --version`. The version in Ubuntu 22.04 (3.37) is too old. |
| [Rust](https://rustup.rs) 1.88 or later | Builds `awa-client`, the program that talks to the models. |
| C build tools | Xcode Command Line Tools on macOS, or `build-essential` on Linux. Rust needs them to build. |
| [Ollama](https://ollama.com) | Runs the models. |
| Git | Downloads the code. |
| `man` and `col` | Used for flag suggestions. Included with macOS; on Debian/Ubuntu they come from `man-db` and `bsdextrautils`. |


You no longer need Git LFS. The model is downloaded from ollama.com during installation.


**Disk space.** Allow about **3 GB**: about 1 GB for the two models inside Ollama, about 1.5 GB for Rust and the client build, and a few dozen MB for the project itself. You need an internet connection to install. After that, everything runs on your computer.


## Install


Installation has four steps: install the tools, start Ollama, download AWA, and run `install.sh`.


### 1. Install the tools


**macOS.** Install Apple's developer tools (if it says they are already installed, continue), then Ollama:


```sh
xcode-select --install
brew install ollama
```


This uses [Homebrew](https://brew.sh). You can also install the Ollama desktop app from [ollama.com/download](https://ollama.com/download) instead.


**Ubuntu or Debian:**


```sh
sudo apt update
sudo apt install -y zsh git sqlite3 curl build-essential man-db bsdextrautils
curl -fsSL https://ollama.com/install.sh | sh
```


If zsh is not your shell, run `chsh -s "$(command -v zsh)"`, then log out and back in.


**All systems.** Install Rust, and press `Enter` when asked to choose the standard installation:


```sh
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source "$HOME/.cargo/env"
```


If you already have Rust, run `rustup update stable` instead. `rustc --version` must show 1.88 or later.


### 2. Start Ollama


`install.sh` needs Ollama running so it can download the models.


- **macOS (Homebrew):** `brew services start ollama` starts it now and at every login. If you installed the desktop app, open it instead.
- **Linux:** the Ollama installer usually starts it for you. If `ollama list` says it can't connect, run `ollama serve` in a separate terminal and leave it open.


Check that it is running:


```sh
ollama list
```


It should print a table header (possibly with no models), not an error.


### 3. Download AWA


```sh
git clone https://github.com/MasterSebas04/CMSI-4071_AustinChamorroCuadrosLangeLaus.git ~/awa
cd ~/awa
```


### 4. Run the installer


```sh
./install.sh
```


The installer:


1. Checks zsh, sqlite3, `man`, `col` and the flag hint data, and prints the command to install anything that is missing. It never uses `sudo` or installs system packages itself.
2. Builds `awa-client` and installs it to `~/.cargo/bin/awa-client`. The first build takes about a minute.
3. Downloads the fine-tuned explanation model `slange3/awa-0.5b` (about 0.5 GB) from ollama.com and registers it in Ollama as `awa-explain`.
4. Asks whether to download `qwen2.5-coder:0.5b-base` (about 0.5 GB), the model that finishes commands when nothing else has a suggestion. Answer `y` to get model autocomplete.
5. Asks whether to add AWA to `~/.zshrc`. Answer `y`. It adds one block between `# >>> awa >>>` and `# <<< awa <<<`, and saves a backup as `~/.zshrc.awa-backup`.


To accept every question without being asked, run `./install.sh --yes`. Other options:


| Option | Effect |
|---|---|
| `--no-client` | Skip building `awa-client`. Explanations then come only from built-in and saved answers. |
| `--no-model` | Skip the Ollama step. |
| `--uninstall` | Remove what the installer added (see [Uninstall](#uninstall)). |
| `--help` | Show these options. |


The installer is safe to run again. If it ends with `Done, with N problem(s) above`, fix what it lists and run `./install.sh` again.


### 5. Open a new terminal


Close the terminal and open a new one, or run `exec zsh`. On the first start you will see:


```text
async-ghost: loaded.
keycatch: on  ->  /home/you/.local/state/keycatch.log
awa: imported 812 commands from /home/you/.zsh_history
```


The import line appears only once. AWA skips entries that don't run on your computer, such as typos and uninstalled programs.


**Trying AWA without changing `~/.zshrc`.** If you answered `n` to step 5 of the installer, or want to test AWA away from your other zsh plugins, run:


```sh
"$HOME/awa/AWA code/awa-shell"
```


This opens a plain zsh with only AWA loaded and an `awa` prompt. Type `exit` to go back.


### After updating


After `git pull`, run `./install.sh` again so the installed `awa-client` matches the code, then open a new terminal.


## Use AWA


### Check that it works


1. Type `pwd`, but do not press `Enter`. Press `Ctrl` + `X`, then `e`:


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
   List each file or directory in the current directory prefixed with its human readable filesize and sorted from smallest to largest   [model awa-explain 0.4s]
   ```


   The first answer can take a few seconds while Ollama loads the model.


### Quick reference


| To do this | Use |
|---|---|
| Explain the command on your line | `Ctrl` + `X`, then `e` |
| Explain a command you pass in | `awa-explain 'command'` |
| Accept a ghost text suggestion | `→` (Right arrow) |
| Hide the suggestion for this line | `←` (Left arrow) |
| Show recent commands | `awa-history 20` |
| Show recent saved explanations | `awa-explanations 20` |
| Import a zsh history file again | `awa-import` (or `awa-import path/to/file`) |
| Limit how many commands are kept | `awa-history-max 500` |
| Delete saved commands and explanations | `awa-clear` |
| Pause or resume the keystroke log | `keycatch-off` / `keycatch-on` |
| See how much CPU, memory, GPU and storage AWA uses | `awa-diagnostics` |


### Explain a command


Type a command and press `Ctrl` + `X`, then `e`. The command does not run. The label after the answer shows where it came from:


| Label | Source |
|---|---|
| `rule` | A built-in answer for `pwd`, `ls`, `ls -la`, `cd`, `cd ..`, `clear`, `whoami`, `date`, `git status` or `git log` |
| `saved` | An earlier model answer, stored in the database |
| `model awa-explain` | A new answer from the local model, through `awa-client` |


- Answers are one line long. The terminal waits for up to 30 seconds while the model answers.
- If a ghost text suggestion is showing, the whole suggestion is explained. The suggested part is shown in `{ }`:


  ```text
  ls -l{a}
  # list every file here, including hidden ones, with details   [rule 0.0s]
  ```


- Saved explanations are cleared automatically when a new terminal starts with a different `AWA_MODEL`.


### Destructive commands


When you press `Enter` on a command that matches a danger rule, AWA explains it and asks before running it:


```text
% rm -rf build
!! DESTRUCTIVE !! # Recursively removes 'build' folder.
Run it? [y/N]
```


Press `y` to run it. Any other key leaves the command on the line (`AWA: not run`) so you can change it.


The rules cover forms of `rm -rf` and `rm -r`, `dd if=`, `mkfs`, writing to `/dev/sd*`, `chmod -R 777`, `git reset --hard`, forced `git push`, `shutdown`, `reboot`, `-delete`, fork bombs, `shred`, `wipefs` and `kill -9 -1`. Explaining such a command with `Ctrl` + `X`, `e` or `awa-explain` also shows `!! DESTRUCTIVE !!`. The autocomplete model and flag hints never suggest a command that matches these rules. History can still suggest one you have run before, but pressing `Enter` on it asks first.


### Ghost text suggestions


Type at least two characters. A dimmed suggestion appears after the cursor, with a short description below the prompt. Press `→` to accept it (this does not run it), or `←` to hide suggestions until you run or clear the line. Typing is never blocked while a suggestion is looked up.


AWA uses the first of these that has an answer:


1. **Manual page flags.** Typing a partial flag completes it from the command's manual page and says what it does, for example `ls --al` → `ls --all` with `# -a, --all: do not ignore entries starting with .`. Subcommands such as `git commit` use their own pages.
2. **Symbol tips.** Right after you type `|`, `&&`, `||`, `;`, `&`, `>`, `>>`, `<`, `2>`, `2>&1`, `&>` or `*`, a line explains what it does.
3. **Your history.** First, what you usually run after your previous command. Then earlier commands that start with what you typed, preferring ones run in this folder, then the most used and most recent. Only commands that succeeded at least once are suggested. When several are equally likely, AWA suggests only the part they share (`sudo pac` → `sudo pacman -S `).
4. **Flag bundles.** While typing short flags together (`tar -cz`), it suggests the flag that most often goes with them (`tar -czf`).
5. **Flag hints.** Right after a command and a space (`ls `), or after a lone `-`, it lists a few useful flags you haven't used much yet. For example (yours depend on your system and history):


   ```text
   % ls
   # try -l: use a long listing format
   # try -a, --all: do not ignore entries starting with .
   # try -h, --human-readable: with -l and -s, print sizes like 1K 234M 2G etc.
   ```


   The flags are ranked by how often people use them, from the NL2Bash dataset (`AWA code/data/`). Flags you've already used three or more times with that command are skipped.
6. **The autocomplete model.** If nothing above matched, AWA waits for a half-second pause in typing, then asks `qwen2.5-coder:0.5b-base` to finish the line, using your last five commands as context. Its guess is shown only if it starts with a real command, isn't destructive, adds no pipes, redirects or `$(...)`, and names no paths that don't exist. This source needs `awa-client` and the autocomplete model.


Manual page wording differs between systems, so flag suggestions and descriptions look different on macOS and Linux. Parsed manual pages are cached in `~/.cache/async-ghost`.


### History and privacy


```text
% awa-history
ran_at               code  command
-------------------  ----  --------------------------------
2026-11-30 18:53:20  0     echo hello
2026-11-30 18:53:47  0     awa-explain 'du -sh * | sort -h'
2026-11-30 18:54:00        awa-history
```


- Commands and explanations are stored in `~/.local/share/awa/awa.db`. Nothing is sent off your computer.
- On the first start, AWA imports your existing zsh history (`$HISTFILE` or `~/.zsh_history`) so suggestions work right away. Imported commands have no folder or exit code.
- Commands that start with a space are not saved. However, asking for a model explanation saves that command and its answer.
- AWA keeps the newest 1000 commands unless you change the limit with `awa-history-max`.
- `awa-clear` asks for confirmation, then deletes saved commands and explanations.
- **Keystroke log.** Every key you type at the prompt is appended, with a timestamp, to `~/.local/state/keycatch.log`. Run `keycatch-off` to stop recording in the current terminal. The file is never deleted automatically; see [Uninstall](#uninstall).


### See AWA's impact on your computer


`awa-diagnostics` asks the explanation model a fixed set of commands and shows what AWA uses while idle and while answering. It usually takes under 10 seconds and saves no explanations. Example from a 16-thread Linux (WSL) computer without a GPU:


```text
                     Idle             Idle             Answering
                     (model unloaded) (model loaded)
CPU                  0.0%             0.0%             50.3% (8.0 of 16 threads)
Memory               43 MB            1.8 GB           1.8 GB
GPU                  none available to Ollama: the model runs on the CPU


Speed: 0.7s per answer, 3.8s for the first one (loads the model)
```


- A storage breakdown follows: the model, Ollama, `awa-client`, your history, the manual page cache and the keystroke log. The downloaded project folder and Rust are not included.
- CPU and memory count only AWA's processes (Ollama, its model process and `awa-client`). CPU is a share of the whole computer.
- "Model unloaded" is the Ollama server on its own. Ollama unloads the model after 5 minutes without questions, unless you changed that.
- GPU use is for the whole GPU, so other programs count there.
- The cost of the zsh plugins themselves and of the autocomplete model is not included.


## Settings


There is no settings file yet. To change a setting, add an `export` line to `~/.zshrc` **above** the `# >>> awa >>>` block, then open a new terminal.


| Variable | Default | Purpose |
|---|---|---|
| `AWA_MODEL` | `awa-explain` | Ollama model used for explanations |
| `AWA_COMPLETE_MODEL` | `qwen2.5-coder:0.5b-base` | Ollama model used for autocomplete |
| `AWA_OLLAMA_URL` | `http://127.0.0.1:11434` | Address of Ollama |
| `AWA_MODEL_COMPLETE` | `1` | `0` turns off model autocomplete |
| `AWA_COMPLETE_HISTORY` | `5` | How many recent commands the autocomplete model sees |
| `AWA_COMPLETE_MINLEN` | `2` | Minimum characters typed before asking the autocomplete model |
| `AWA_COMPLETE_PAUSE` | `0.5` | Seconds to wait after typing stops before asking the autocomplete model |
| `AWA_COMPLETE_TIMEOUT_MS` | `2500` | How long to wait for an autocomplete answer before giving up |
| `GHOST_FLAG_HINTS` | `1` | `0` turns off flag hints |
| `GHOST_FLAG_HINTS_COUNT` | `3` | How many flag hints to show |
| `GHOST_SYMBOL_TIPS` | `1` | `0` turns off symbol tips |
| `AWA_IMPORT_HISTORY` | `1` | `0` skips the one-time zsh history import |
| `AWA_DIR` | `~/.local/share/awa` | Folder for the database |
| `KEYCATCH_LOG` | `~/.local/state/keycatch.log` | Keystroke log file |


## Stop and uninstall


### Stop using AWA


There is no `awa off` command.


- To open a shell without AWA, run `zsh -f`. This skips all your usual shell settings.
- To turn AWA off in new terminals, run `./install.sh --uninstall` (below), or delete the `# >>> awa >>>` block from `~/.zshrc`.
- To stop Ollama on macOS, run `brew services stop ollama` (or quit the desktop app). On Linux, run `sudo systemctl stop ollama`. If you started it with `ollama serve`, press `Ctrl` + `C` in that terminal.


### Uninstall


1. From the project folder, run the uninstaller. It removes the block from `~/.zshrc` (backup in `~/.zshrc.awa-backup`), uninstalls `awa-client`, clears the manual page cache, and asks whether to delete your history and saved explanations:


   ```sh
   cd ~/awa
   ./install.sh --uninstall
   ```


2. While Ollama is running, remove the models:


   ```sh
   ollama rm awa-explain slange3/awa-0.5b qwen2.5-coder:0.5b-base
   ```


3. Delete the keystroke log, which the uninstaller leaves in place:


   ```sh
   rm -f ~/.local/state/keycatch.log
   ```


4. Delete the downloaded project. Check first that it holds no work you want to keep.


   ```sh
   rm -rf ~/awa
   ```


5. Close your terminal and open a new one.


Ollama and Rust stay installed. If nothing else uses them, you can remove Rust with `rustup self uninstall` and, on macOS, Ollama with `brew uninstall ollama`.


## Troubleshooting


| Problem | What to try |
|---|---|
| `Ollama isn't running` during install | Start it (installation step 2), check `ollama list` works, then run `./install.sh` again. |
| `cargo not found` during install | Install Rust (installation step 1), run `source "$HOME/.cargo/env"`, then run `./install.sh` again. |
| `build failed; details in .install-cargo.log` | Open that file in the project folder. If it mentions `edition` or `1.88`, run `rustup update stable`. If a linker or `cc` is missing, install the C build tools. |
| `awa-client is not installed` | Run `./install.sh` again, then open a new terminal. If `command -v awa-client` prints nothing, run `source "$HOME/.cargo/env"`. |
| `no answer: is Ollama running, with the awa-explain model?` | Start Ollama. Check that `ollama list` shows `awa-explain`; if not, run `./install.sh` again. To see the underlying error, run `awa-client explain 'ls'`: `Connect error` means Ollama is not reachable, and `404` usually means the model is missing. |
| `couldn't download slange3/awa-0.5b` | Check your internet connection, then run `./install.sh` again. |
| No model autocomplete | Check that `ollama list` shows `qwen2.5-coder:0.5b-base`. If not, run `ollama pull qwen2.5-coder:0.5b-base`. Model suggestions only appear when no other source has one. |
| The installer warns about `zsh-autosuggestions` | That plugin also draws gray text and conflicts with AWA. Turn it off in `~/.zshrc`, or use `"$HOME/awa/AWA code/awa-shell"`. |
| `Ctrl` + `X`, `e` does nothing | Run `bindkey '^Xe'`. It should show `_awa_explain_widget`. Make sure the AWA block is at the end of `~/.zshrc`, after other plugins. |
| No ghost text | Type at least two characters and pause. Check that `async-ghost: loaded.` appeared when the terminal opened. |
| `async-ghost: flag hints are off` | The data in `AWA code/data/` is missing. Run `./install.sh` again and let it rebuild it (needs `python3`). |
| No flag suggestions | Check that `man ls` works and that `col` is installed (`bsdextrautils` on Debian/Ubuntu). |
| History is not saved | Check that `sqlite3 --version` is 3.38 or later. |
| Git cannot read the repository | Check that your GitHub account has access and that you are signed in. |
| Installing training packages fails | Use Python 3.11 to 3.14. On a Mac, use macOS 14 or later on Apple Silicon. |


## Tests


Run everything from the project folder:


```sh
./run_tests.sh
```


Or only some parts, for example `./run_tests.sh zsh rust`. None of the tests need Ollama, the models or a GPU, and they never touch your real AWA history.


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
     └──> awa-client (Rust) ──> Ollama ──┬──> awa-explain model (explanations)
                                         └──> qwen2.5-coder:0.5b-base (autocomplete)
```


Everything in this diagram runs on your computer.


`AWA code/awa.plugin.zsh` loads the plugins in order: `awa-history` (database), `awa-explain` (explanations and the destructive-command check), `awa-diagnostics`, `async-ghost` (ghost text) and `keycatch` (keystroke log). `awa-client` has two commands: `awa-client explain '<command>'` and `awa-client complete '<typed>'`.


| Folder | Contents |
|---|---|
| `AWA code/` | zsh plugins, `awa-shell`, the database layout (`db/`) and the flag hint data (`data/`) |
| `awa-client/` | Rust client that asks the models for explanations and completions |
| `senior_proj_model_train/` | Dataset building, training, evaluation and the comparison app for the explanation model |
| `website/` | Project website |
| `documents/` | Proposal, requirements, development plan and design |
| `biweekly_reports/` | Progress reports |
| `homework/` | Course assignments and feedback |


## Support


Who to contact:
- Diego Cuadros (dcuadros@lion.lmu.edu)
- Jason Chamorro (jchamor1@lion.lmu.edu)
- Quinn Austin (qaustin@lion.lmu.edu)
- Sebastian Lange (slange3@lion.lmu.edu)
- Nicolas Laus (nlaus@lion.lmu.edu)



