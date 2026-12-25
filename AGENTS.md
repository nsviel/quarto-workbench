# Instructions for agents

- Proportionate validation: the most targeted test while working, the others once
  at the end if the diff touches what they cover. Commands:
  [docs/quarto-workbench.md](docs/quarto-workbench.md#validation), which says
  what each category of change needs.
- Assert, do not look: geometry, visibility, selection, styling, model and saved
  state are checked in the scenario. Screenshots only to qualify something visual,
  to diagnose a failure, or for what no assertion can establish; they are not
  taken on a successful run, and those a failure leaves are read one at a time and
  only when its text does not explain it. Report measurements, assertions and
  failures as short text, not as dumps.
- Wait on a condition, a process handle or the harness's completion signal. No
  `pgrep` on a command line, which matches the shell that waits.
- A window without the native plugins is a degraded mode: it qualifies nothing.
- Offscreen tests, temporary `HOME` and XDG directories, synthetic courses or
  copies. Never the original courses.
- The operator installs (`./install`) and runs the trials in a graphical session.
- Code copied from the dotfiles (see README): no shared library.
- Commit when asked or when a piece of work is closed; no remote publication
  without an explicit request.
