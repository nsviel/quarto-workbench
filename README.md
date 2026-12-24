# Quarto Workbench

Édition structurelle des présentations Quarto/Reveal.js (Quickshell, Arch Linux).

```sh
./install
quarto-workbench [dossier]
```

Usage, installation, limites et tests : [docs/quarto-workbench.md](docs/quarto-workbench.md).

## Origine

Extrait des dotfiles au commit `e6c39fd4697700b12873be4e49c59e231c4d5ba8`
(`modules/session/quickshell`, `lib/applications/ai`,
`lib/infrastructure/dotfiles_paths.py`). L'historique antérieur reste là-bas.

`src/core/{ui,files,ai,terminal,paths}`, `src/modules/files` et
`plugins/terminal` sont des **copies** de composants des dotfiles. Il n'y a ni
bibliothèque commune ni synchronisation : la divergence est assumée, et un
correctif utile des deux côtés se reporte à la main.

```
install, bin/, share/    installation et lancement
shell.qml                point d'entrée Quickshell
src/workbench, src/core/workbench    l'application (QML, backend Python)
src/core/*, src/modules/files        composants copiés
plugins/                 coloration QMD (C++) et QMLTermWidget patché
tests/
```

Licence des composants repris : voir [LICENSE](LICENSE) (GPL-3.0).

- Bascule depuis les dotfiles : [docs/dotfiles-cleanup.md](docs/dotfiles-cleanup.md).
