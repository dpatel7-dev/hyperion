# The Hyperion Lab

Work on Hyperion from a web page instead of a Codespace:
**https://djp7.pythonanywhere.com/hyperion/lab**

It looks like the suite's terminal apps: a dark terminal window (traffic lights, boxes with their names
cut into the border, keys along the bottom) sitting on the DiceOS page's paper.

- **Files** on the left, from two repos: **hyperion** (the chip) and **hyperion-hardware** (the board it
  runs on, under `hardware/`). Click one to open it. **⌘K** (or Ctrl + K) finds a file.
- **The editor** in the middle, with tabs and colours for Verilog. These can be changed: `verilog/` and
  `simulation/` (the chip), and the board's `rtl/`, `sim/` and `boards/`. Everything else is read only.
  Your changes stay in your browser until you run or save them. **Ctrl + Enter** runs the tests that use
  the file you're in (for a board file: the board check). You can also drop `.v` files onto the page.
- **The terminal** underneath. While GitHub works, every test shows up there the moment it finishes,
  from both GitHub computers (the tests, and the board check), and a line each time GitHub moves on to
  the next step.
- **Panels** next to the terminal (Alt + 1 to 6): **github** (each GitHub computer and which step it's
  on), **tests** (all 61, how they did last time, a ▶ to run any one), **report** (with **Copy report
  for Claude**), **board** (the real board build and the virtual board), **waves**.
- **🔔** at the top: be told when a run finishes, with a notification (and the tab's title), so a run
  you start before bed is waiting for you in the morning.

## Terminal commands

| Type | What it does |
| --- | --- |
| `test` | run the tests your changes use (every test if you haven't changed anything) |
| `test all` | every test, with your changes in place |
| `test tpu`, `test bf16 lora` | the tests whose names match |
| `test file` | the tests that use the file you have open |
| `board` | the board check: a real ULX3S 85F build, the Arty A7-100T fit, and the virtual board |
| `ping` | check the connection: does GitHub have this website's Lab secret? (about a minute) |
| `stop` | stop the run that's going (on GitHub too) |
| `doctor` | everything the Lab knows about itself, and what to fix |
| `ls hardware/rtl`, `tree`, `cat mac_unit.v`, `open hyperion_tpu.v:120` | look around (open goes to a line) |
| `grep busy`, `grep "always @" hardware/rtl` | find words in the files |
| `new verilog/my_unit.v`, `new hardware/rtl/my_part.v` | start a new file |
| `changes`, `diff`, `undo <file>` | what you changed, line by line, or throw it away |
| `tests`, `report`, `copy`, `runs`, `run 2` | the test list, the last report, copy it, your earlier runs |
| `compare`, `compare 1 3` | what changed between two runs: tests that broke or got fixed, gates up or down |
| `save My title` | a change that passed becomes a pull request (one in each repo it changed) |
| `set board off`, `set waves all`, `set synth off` | the run options |
| `notify on`, `key YOUR-KEY`, `look night`, `clear`, `help` | everything else |

Flags work with `test`: `--board`, `--no-board`, `--waves all`, `--no-synth`. `./run_tests.sh all`,
`git status` and `git diff` work too. It isn't a real shell: the tools run on GitHub's computers.

## The board check

On its own GitHub computer, at the same time as the tests, the
[hyperion-hardware](https://github.com/dpatel7-dev/hyperion-hardware) repo checks the board:

- **The real build.** Hyperion's TPU, as a 16×16 tile, synthesized, placed and routed for a **ULX3S 85F**
  (Lattice ECP5) with the real pins: does it fit, can it run at 50 MHz, and the **bitstream** (the file you
  load onto the board). Each part's fit is estimated too, and so is the whole board on an **Arty A7-100T**.
- **The virtual board.** The board in simulation, with the real world around it: power coming on, a
  computer whose clock runs 3.5% fast or slow, noise on the wire, the reset button pressed in the middle of
  a command (it bounces), a program that stops halfway, commands sent faster than Hyperion can answer, the
  LEDs watched. The computer's side is `host/hyperion_board.py`, the same program that talks to the real
  board.

A change to a board file always gets the board check: that's what tests it.

## How it works

```
 Lab page                 the website                     GitHub (the Lab workflow, in this repo)
 ────────                 ───────────                     ───────────────────────────────────────
 key + your code  ──────▶ checks the key, keeps the job,
                          asks GitHub to start "Lab"  ──▶ run:   gets the job, runs tools/lab.py
                                                          board: hyperion-hardware's lab-board.yml:
                                                                 the board build and the virtual board
                          looks at the run on GitHub      send:  joins the two, signs the report,
 the report  ◀──────────  checks the signature,      ◀──        sends it back
                          keeps the report
 Save to GitHub ────────▶ a branch, a commit and a pull request in each repo the change touched
```

- `.github/workflows/lab.yml` is the workflow. `run` and `board` run whatever was pasted, so they get
  **no secrets at all**. `send` runs on a fresh machine, never runs any pasted code, and is the only part
  that sees `HYPERION_LAB_SECRET`. The board job is a reusable workflow that lives in hyperion-hardware
  (`.github/workflows/lab-board.yml`), so everything about boards stays in that repo, and only this repo
  needs the secret.
- The secret never leaves GitHub. `send` uses it to make a **signature** of the report, and the website
  (which has the same secret) checks it. A report somebody made up won't match, so it's refused.
- **When the report doesn't come back.** The website also looks at the run on GitHub (every 12 seconds,
  while the page is open). Once GitHub has finished and no report arrived, the run is closed with the
  reason, instead of looking like it's still running forever. Nearly always the reason is that
  `HYPERION_LAB_SECRET` on GitHub isn't the website's Lab secret: the Lab then shows both secrets' **ids**
  (the first 8 letters of their SHA-256, which give nothing away) and how to fix it.
- **ping** sends a job with nothing to run. GitHub fetches it, signs an answer and sends it back: if the
  website takes it, everything is connected. It takes about a minute, mostly GitHub starting a computer.
- `tools/lab.py` runs the tests, side by side (one per processor). It reads the test list from
  `run_tests.sh list`, so a test added to `run_tests.sh` is in the Lab too.
- While they run, `tools/lab.py` (and the board check) send each line to the Lab's terminal on the website
  (`--log-url`). Each GitHub computer gets its own **log key** from the website, once, with the job: it can
  only add lines to that run's terminal, and only while it runs.
- The run's name on GitHub has the job's id in it (`Hyperion Lab <id>`): that's how the website finds it.
- `.github/workflows/tests.yml` runs on every push and pull request: `./run_tests.sh all` and the Lab's
  own self-test (`python3 tools/lab.py --selftest`). That's the **Tests** badge on the README.
- Saving only ever writes the files that were tested, starting from the exact commit the Lab tested.

The Lab key stops strangers using your GitHub minutes: without it, nothing runs and nothing is saved.
After 8 wrong keys in an hour, that address has to wait. The website also starts at most 20 runs an hour.

**One thing to know:** these repositories are public, so anyone can open a Lab run on GitHub's Actions
tab and see the code that was tested and its report. Don't paste anything secret into the Lab.

## Setting it up (once)

The website's README (project-site, "The Hyperion Lab") has every step. In short:

1. Make a **fine-grained GitHub token** for **hyperion** and **hyperion-hardware**, with **Actions**,
   **Contents** and **Pull requests** set to **Read and write**, and nothing else. (Actions starts the
   tests. Contents and Pull requests are only for Save to GitHub.)
2. On PythonAnywhere: `cd ~/project-site && python3 site_hyperion.py setup`, paste the token, and press
   Enter for the rest. It prints a **Lab secret** and a **Lab key**.
3. Here, on GitHub: **Settings > Secrets and variables > Actions > New repository secret**, name
   `HYPERION_LAB_SECRET`, and paste the Lab secret. (Only this repo needs it.)
4. `python3 site_hyperion.py check`, reload the website, sign in, and type `ping`.

## Running the Lab's tests yourself

`tools/lab.py` works in a Codespace too:

```bash
python3 tools/lab.py --all                                   # every test, with a report
python3 tools/lab.py --file verilog/attention_unit.v         # the tests that use this file
python3 tools/lab.py --file verilog/softmax_unit.v --sim-only
python3 tools/lab.py --all --waves all --out report.json     # waveforms too, in report.json
python3 tools/lab.py --selftest                              # does the Lab itself work?
```

The board check is in hyperion-hardware: `python3 tools/board.py` (with the OSS CAD Suite) and
`python3 tools/hwtest.py` (the virtual board, with iverilog).

## When something goes wrong

| What you see | What to do |
| --- | --- |
| "The Lab isn't set up on this website yet" | Do the setup above. |
| "That isn't the Lab key" | `python3 site_hyperion.py show` on PythonAnywhere prints it. |
| "The report never arrived" / the secret ids don't match | `python3 site_hyperion.py show`, copy the Lab secret, paste it into `HYPERION_LAB_SECRET` on GitHub (Settings > Secrets and variables > Actions > the pencil), then `ping`. |
| "GitHub didn't accept the token" | The token ran out or was deleted. Make a new one and run `setup` again (it keeps your key and secret). |
| "GitHub can't find the Lab workflow" | `lab.yml` isn't on `main` yet: merge the pull request. |
| "GitHub never started the Lab run" | GitHub was busy, or Actions is turned off for the repo. Look at the Actions tab, then run it again. |
| "The GitHub token can start tests but can't save changes yet" | Give the token Contents and Pull requests: Read and write, on both repos. |
| "The board check didn't finish" | Open the GitHub run: the **board** job's log says what happened. |
