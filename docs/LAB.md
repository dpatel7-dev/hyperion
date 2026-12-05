# The Hyperion Lab

Work on Hyperion from a web page instead of a Codespace:
**https://djp7.pythonanywhere.com/hyperion/lab**

It's a little computer for the chip, on the same paper as the DiceOS page (day or night):

- **Files** on the left: every file in this repository, straight from GitHub. Click one to open it.
- **The editor** in the middle, with tabs and colours for Verilog. Files in `verilog/` and `simulation/`
  can be changed (the rest are read only). Your changes stay in your browser until you run or save them.
  **Ctrl + Enter** runs the tests that use the file you're in.
- **The terminal** underneath. While GitHub works, every test shows up there the moment it finishes,
  from both GitHub computers (the tests, and the board check).
- **Tests, Report, Board and Waves**: panels next to the terminal. Tests lists all 63 with how they did
  last time, and a ▶ to run any one. Report has **Copy report for Claude**.

## Terminal commands

| Type | What it does |
| --- | --- |
| `test` | run the tests your changes use (every test if you haven't changed anything) |
| `test all` | every test, with your changes in place |
| `test attention`, `test bf16 uart` | the tests whose names match |
| `test file` | the tests that use the file you have open |
| `board` | the board check on its own: does it fit on a Tang Nano 20K, how fast, and the bitstream |
| `ls verilog`, `tree`, `cat mac_unit.v`, `open attention_unit` | look around |
| `new verilog/my_unit.v` | start a new file (a testbench goes in `simulation/`) |
| `changes`, `diff`, `undo <file>` | what you changed, line by line, or throw it away |
| `tests`, `report`, `copy`, `runs`, `run 2` | the test list, the last report, copy it, your earlier runs |
| `save My title` | a change that passed every test becomes a pull request |
| `set board off`, `set waves all`, `set synth off` | the run options |
| `key YOUR-KEY`, `look night`, `clear`, `help` | sign in, night, clear the screen, everything else |

Flags work with `test`: `--board`, `--no-board`, `--waves all`, `--no-synth`. `./run_tests.sh all`,
`git status` and `git diff` work too. It isn't a real shell: the tools run on GitHub's computers.

The report says what passed, what failed, the error lines, the signals when it stopped, and what you
changed. Press **Copy report for Claude** (or type `copy`) and paste it into the chat.

Three more things come with a run:

- **Waveforms.** When a simulation fails, the Lab records what every signal did and draws it, so you can
  see the moment it went wrong. Drag to move along, use the buttons (or Ctrl + scroll) to zoom, and point
  at a moment to read every value. You can also ask for waveforms of the first 4 tests, passed or not.
- **The board check.** On its own GitHub computer, at the same time as the tests, Hyperion is built for a
  real board, the **Sipeed Tang Nano 20K**: does it fit, how fast can it run, and the bitstream (the file
  you load onto the board). It also estimates whether each part would fit on the board on its own.
- **Save to GitHub.** When your change passes every test, **Save to GitHub** turns it into a pull request
  (one commit, on a new `lab/...` branch). GitHub runs the Tests on it again; merge it when it's green.
  Nothing you paste changes Hyperion until you merge.

## How it works

```
 Lab page                 the website                     GitHub (the Lab workflow)
 ────────                 ───────────                     ─────────────────────────
 key + your code  ──────▶ checks the key, keeps the job,
                          asks GitHub to start "Lab"  ──▶ run:   gets the job, runs tools/lab.py
                                                          board: gets the job, runs tools/board.py
                                                          send:  joins the two, signs the report,
 the report  ◀──────────  checks the signature,      ◀──        sends it back
                          keeps the report
 Save to GitHub ────────▶ makes a branch, a commit and a pull request with the tested files
```

- `.github/workflows/lab.yml` is the workflow. `run` and `board` run whatever was pasted, so they get
  **no secrets at all**. `send` runs on a fresh machine, never runs any pasted code, and is the only part
  that sees `HYPERION_LAB_SECRET`.
- The secret never leaves GitHub. `send` uses it to make a **signature** of the report, and the website
  (which has the same secret) checks it. A report somebody made up won't match, so it's refused.
- `tools/lab.py` runs the tests, side by side (one per processor). It reads the test list from
  `run_tests.sh list`, so a test added to `run_tests.sh` is in the Lab too. A job can name the tests to
  run (`"tests": [...]`).
- While they run, `tools/lab.py` and `tools/board.py` send each line to the Lab's terminal on the website
  (`--log-url`). Each GitHub computer gets its own **log key** from the website, once, with the job: it can
  only add lines to that run's terminal, and only while it runs. The signed report at the end is what
  counts; the lines are there so you can watch.
- `tools/board.py` is the board check. It uses yosys, nextpnr-himbaechel and gowin_pack from the
  [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build), which GitHub installs.
- `.github/workflows/tests.yml` runs on every push and pull request: `./run_tests.sh all`, the Lab's own
  self-test (`python3 tools/lab.py --selftest`), and the board build, which keeps the newest bitstream in
  the run's **Artifacts**. That's the **Tests** badge on the README.
- Saving only ever writes the `verilog/` and `simulation/` files that were tested, starting from the exact
  commit the Lab tested. It can't touch anything else.

The Lab key stops strangers using your GitHub minutes: without it, nothing runs and nothing is saved.
After 8 wrong keys in an hour, that address has to wait. The website also starts at most 20 runs an hour.

**One thing to know:** this repository is public, so anyone can open a Lab run on GitHub's Actions tab
and see the code that was tested and its report. Don't paste anything secret into the Lab.

## Setting it up (once)

The website's README (project-site, "The Hyperion Lab") has every step. In short:

1. Make a **fine-grained GitHub token** that can only touch this repository, with **Actions**,
   **Contents** and **Pull requests** set to **Read and write**, and nothing else. (Actions starts the
   tests. Contents and Pull requests are only for Save to GitHub.)
2. On PythonAnywhere: `cd ~/project-site && python3 site_hyperion.py setup`, paste the token, and press
   Enter for the rest. It prints a **Lab secret** and a **Lab key**.
3. Here, on GitHub: **Settings > Secrets and variables > Actions > New repository secret**, name
   `HYPERION_LAB_SECRET`, and paste the Lab secret.
4. `python3 site_hyperion.py check`, reload the website, and try it.

Already set up, with a token that only has Actions? Edit the token on GitHub (your picture > Settings >
Developer settings > Fine-grained tokens > hyperion-lab > **Edit**), set Contents and Pull requests to
Read and write, and press **Update**. The key and the secret stay the same.

## Running the Lab's tests yourself

`tools/lab.py` works in a Codespace too:

```bash
python3 tools/lab.py --all                                   # every test, with a report
python3 tools/lab.py --file verilog/attention_unit.v         # the tests that use this file
python3 tools/lab.py --file verilog/softmax_unit.v --sim-only
python3 tools/lab.py --all --waves all --out report.json     # waveforms too, in report.json
python3 tools/lab.py --selftest                              # does the Lab itself work?
```

It prints the same report the website shows. The board check needs the OSS CAD Suite:
`python3 tools/board.py` (everything) or `python3 tools/board.py --build-only` (just the board build).

## When something goes wrong

| What you see | What to do |
| --- | --- |
| "The Lab isn't set up on this website yet" | Do the setup above. |
| "That isn't the Lab key" | `python3 site_hyperion.py show` on PythonAnywhere prints it. |
| "GitHub didn't accept the token" | The token ran out or was deleted. Make a new one and run `setup` again (it keeps your key and secret). |
| "GitHub can't find the Lab workflow" | `lab.yml` isn't on `main` yet: merge the pull request. |
| Stuck on **Waiting for GitHub** | Open the link the page shows (Actions > Lab). If the run failed at "Send", the secret on GitHub doesn't match the website's: paste it again from `python3 site_hyperion.py show`. |
| "The signature doesn't match" | Same thing: `HYPERION_LAB_SECRET` on GitHub isn't this website's Lab secret. |
| "The GitHub token can start tests but can't save changes yet" | Give the token Contents and Pull requests: Read and write (above). |
| "The board check didn't finish" | Open the GitHub run: the **board** job's log says what happened. |
