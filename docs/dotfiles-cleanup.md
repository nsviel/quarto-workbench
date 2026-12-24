# Bascule : retirer l'ancien Workbench des dotfiles

À faire **après** la validation graphique. Rien n'a encore été modifié dans les
dotfiles. [`dotfiles-cleanup.patch`](dotfiles-cleanup.patch) est calculé sur le
commit `e6c39fd4` :

- retire les sources, le plugin, les tests et la documentation de Workbench ;
- retire sa compilation du module `session/quickshell` et de `test-quickshell.sh` ;
- raccorde le bouton Teaching à `~/.local/bin/quarto-workbench`.

```sh
cd ../Dotfiles
git apply --index --check ../quarto-workbench/docs/dotfiles-cleanup.patch
git apply --index ../quarto-workbench/docs/dotfiles-cleanup.patch
git commit -m "Move Quarto Workbench to its own repository"
# Liens que l'installateur des dotfiles ne gère plus, et ancien plugin.
rm ~/.local/bin/dotfiles-workbench ~/.local/share/applications/dotfiles-workbench.desktop
rm -r ~/.cache/dotfiles/quickshell/workbench
```

Fermer l'ancienne fenêtre avant. Les données sous
`~/.local/state/dotfiles/quickshell/workbench/` ne sont pas touchées ; relancer
une dernière fois `./install` avant de les supprimer un jour, pour reprendre les
copies `recovery/` tardives.

Conservés volontairement dans les dotfiles : les paquets du module Quickshell,
les tokens de `Config.qml`, et `ColorPicker`, `ColorNotation`, `FileViewer` et
`DirectoryPicker`, que la barre n'utilise plus après le retrait. Leur élagage
est un chantier distinct.

Vérifié sur un clone avec le patch appliqué : `test-quickshell.sh`,
`test-modules.sh` et `test_files.py` passent ; les deux échecs de
`tests/paths/test_paths.py` existent à l'identique sans le patch.
