# The Hyperion Lab

Test Hyperion from a web page instead of a Codespace:
**https://djp7.pythonanywhere.com/hyperion/lab**

You can:

- **Run every test**, on the chip exactly as it is on GitHub.
- **Test a change**: load a file (say `verilog/attention_unit.v`), change it, and the Lab runs only the
  tests that use that file (or all of them, if you tick the box).
- **Test new code**: paste a part that isn't in Hyperion yet (and a testbench for it, if you have one).
  The Lab checks it compiles, checks it turns into gates, and runs your testbench.

A few minutes later the report shows up on the page. Press **Copy report for Claude** and paste it into
the chat: it says what passed, what failed, the error lines, and what you changed.

Nothing you paste in the Lab changes the code on GitHub. It's only tested.

## How it works

```
 Lab page                 the website                     GitHub (the Lab workflow)
 ────────                 ───────────                     ─────────────────────────
 key + your code  ──────▶ checks the key, keeps the job,
                          asks GitHub to start "Lab"  ──▶ run:  gets the job from the website,
                                                                runs tools/lab.py, keeps the report
                                                          send: signs the report and sends it back
 the report  ◀──────────  checks the signature,      ◀──
                          keeps the report
```

- `.github/workflows/lab.yml` is the workflow. Its first part (`run`) runs whatever was pasted, so it
  gets **no secrets at all**. The second part (`send`) runs on a fresh machine, never runs any pasted
  code, and is the only part that sees `HYPERION_LAB_SECRET`.
- The secret never leaves GitHub. `send` uses it to make a **signature** of the report, and the website
  (which has the same secret) checks it. A report somebody made up won't match, so it's refused.
- `tools/lab.py` is what runs the tests. It reads the test list from `run_tests.sh list`, so a test
  added to `run_tests.sh` is in the Lab too.
- `.github/workflows/tests.yml` runs `./run_tests.sh all` every time something is pushed, and on every
  pull request. That's the **Tests** badge on the README.

The Lab key stops strangers using your GitHub minutes: without it, nothing runs. After 8 wrong keys in
an hour, that address has to wait. The website also starts at most 20 runs an hour.

**One thing to know:** this repository is public, so anyone can open a Lab run on GitHub's Actions tab
and see the code that was tested and its report. Don't paste anything secret into the Lab.

## Setting it up (once)

The website's README (project-site, "The Hyperion Lab") has every step. In short:

1. Make a **fine-grained GitHub token** that can only touch this repository, with **Actions: Read and
   write** and nothing else.
2. On PythonAnywhere: `cd ~/project-site && python3 site_hyperion.py setup`, paste the token, and press
   Enter for the rest. It prints a **Lab secret** and a **Lab key**.
3. Here, on GitHub: **Settings > Secrets and variables > Actions > New repository secret**, name
   `HYPERION_LAB_SECRET`, and paste the Lab secret.
4. `python3 site_hyperion.py check`, reload the website, and try it.

The workflow only exists on GitHub once `lab.yml` is on the `main` branch, so merge the pull request
that adds it first.

## Running the Lab's tests yourself

`tools/lab.py` works in a Codespace too:

```bash
python3 tools/lab.py --all                                   # every test, with a report
python3 tools/lab.py --file verilog/attention_unit.v         # the tests that use this file
python3 tools/lab.py --file verilog/softmax_unit.v --sim-only
```

It prints the same report the website shows.

## When something goes wrong

| What you see | What to do |
| --- | --- |
| "The Lab isn't set up on this website yet" | Do the setup above. |
| "That isn't the Lab key" | `python3 site_hyperion.py show` on PythonAnywhere prints it. |
| "GitHub didn't accept the token" | The token ran out or was deleted. Make a new one and run `setup` again (it keeps your key and secret). |
| "GitHub can't find the Lab workflow" | `lab.yml` isn't on `main` yet: merge the pull request. |
| Stuck on **Waiting for GitHub** | Open the link the page shows (Actions > Lab). If the run failed at "Send", the secret on GitHub doesn't match the website's: paste it again from `python3 site_hyperion.py show`. |
| "The signature doesn't match" | Same thing: `HYPERION_LAB_SECRET` on GitHub isn't this website's Lab secret. |
