# Instructions for agents

- Proportionate validation: the most targeted test while working, the others once
  at the end if the diff touches what they cover. Commands:
  [docs/quarto-workbench.md](docs/quarto-workbench.md#validation).
- A window without the native plugins is a degraded mode: it qualifies nothing.
- Offscreen tests, temporary `HOME` and XDG directories, synthetic courses or
  copies. Never the original courses.
- The operator installs (`./install`) and runs the trials in a graphical session.
- Code copied from the dotfiles (see README): no shared library.
- Commit when asked or when a piece of work is closed; no remote publication
  without an explicit request.
