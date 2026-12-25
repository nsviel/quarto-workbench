# Quarto Workbench

Application Quickshell d'édition structurelle des présentations Quarto/Reveal.js.
Le `.qmd` reste la seule source de vérité : il se modifie aussi dans Zed et se
compile sans l'application.

## Lancement

Depuis le bouton Teaching des dotfiles (une fois raccordé), depuis le lanceur
d'applications, ou :

```sh
quarto-workbench               # reprend le dernier dossier de travail
quarto-workbench <dossier>     # ouvre ce dossier
```

La fenêtre ne recharge pas sa configuration à chaud : une modification du dépôt
prend effet à la prochaine ouverture, sans reconstruire sous les doigts un
éditeur, ses conversations et ses terminaux.

Aucun dossier n'est présélectionné. Au premier lancement, **Open folder** (ou
`Ctrl+O`, ou le bouton du dossier à gauche de la barre d'outils) choisit le dossier de
travail ; il est repris aux ouvertures suivantes. Un dossier de plus de 200
fichiers `.qmd` est refusé.

Le sélecteur est l'explorateur Files (copié des dotfiles) affiché
par-dessus la fenêtre, ouvert sur le dossier de travail courant (sinon le dossier
personnel). **Open** valide le dossier affiché, pas la ligne sélectionnée ;
**Cancel** ou `Échap` ferme sans rien changer. Les raccourcis de la fenêtre sont
suspendus tant qu'il est affiché.

La fenêtre est une fenêtre ordinaire, distincte de la barre : elle se place en
mosaïque, se redimensionne et se maximise. Une seule instance est ouverte.

## Projet et présentations

Le dossier ouvert est le **projet**. Une **présentation** est l'ensemble des
documents qui ont la même racine Quarto : le dossier du `_quarto.yml` le plus
proche, sinon celui du document. Un projet en contient une ou plusieurs (par
exemple un dossier `CM` et ses cours), sans manifeste ni fichier ajouté. Ouvrir
une présentation seule reste possible.

La présentation active est celle du document actif, dans les deux modes. Dès
qu'il y en a plusieurs, un sélecteur à côté du dossier la nomme et permet d'en
changer ; choisir une diapo d'une autre dans **Structure** ou **Overview** la
change aussi. Ces deux vues continuent de montrer tout le projet.

| Propre à chaque présentation | Commun à la fenêtre |
|---|---|
| dernier document et diapo, réglage **Code: skip/run**, ressources, classes et shortcodes proposés, rendu et son journal | historique d'annulation, onglets d'assistant et de terminal, onglet **Errors**, disposition |

Changer de présentation enregistre d'abord la saisie en cours ; rien n'est changé
tant que l'enregistrement échoue ou qu'un conflit n'est pas réglé. Un terminal déjà ouvert garde son dossier ;
un nouveau démarre dans celui du document actif. **Ctrl+Z** pouvant atteindre une
présentation qui n'est plus affichée, un message le signale, comme à
l'application d'une proposition de l'assistant ailleurs qu'à l'écran.

## Disposition

Trois colonnes, qui occupent d'abord 20, 52 et 28 % de la fenêtre :

| Colonne | Contenu |
|---|---|
| gauche, navigation | **Structure** |
| centre, travail | **Slide**, et sous elle l'éditeur ; ou **Overview** à leur place |
| droite, outils | **Resources**, sous elle le dock (assistant, terminal), et tout en bas les diagnostics |

Les deux colonnes latérales se redimensionnent par leur séparateur et se replient
chacune par son bouton de la barre d'outils (**Structure**, **Tools**) ; le centre
prend la place, avec des largeurs minimales en petite fenêtre. Les diagnostics suivent le repli de la colonne de droite. Dans les colonnes
centrale et droite, le séparateur horizontal se déplace, et chacun des quatre
panneaux se replie jusqu'à son en-tête ou prend toute sa colonne le temps voulu
(bouton d'agrandissement, qui rend ensuite la disposition précédente ; à droite,
la place au-dessus des diagnostics). Aucun
panneau n'est recréé : sessions, conversations, processus et défilements restent.

- **Structure** : sous son en-tête, arborescence du cours avec vignettes, sur toute la hauteur,
  sélection simple ou multiple, opérations structurelles. Le bouton à droite de
  l'en-tête replie d'un coup les couvertures, sections et blocs de tous les
  documents, puis les déplie ; les documents gardent leur état.
- **Éditeur** : la source QMD de la seule sélection, avec les numéros de ligne du
  fichier. Son en-tête porte annuler, rétablir, recompiler, chercher, agrandir et
  replier.
- **Slide** : l'image au format natif de la diapo, dans le plus grand cadre
  possible, et sa barre, centrées dans la hauteur du panneau.

À gauche de la barre d'outils, le bouton du dossier ouvert le nomme par ses deux
derniers niveaux (`CM1 / fr`), son chemin complet en infobulle ; suivent le
sélecteur de [présentation](#projet-et-présentations), s'il y en a plusieurs, et
le document actif, en teinte secondaire (omis quand il porte le même nom). Au centre de la fenêtre, quelle que soit la largeur
des deux côtés, le sélecteur des deux modes, l'actif sur un fond coloré :

- **Overview** (`Ctrl+Shift+O`) remplace l'éditeur et la diapo par **une colonne par
  document** sous son nom ; les colonnes latérales restent. Passer dans l'éditeur
  le quitte. Chaque colonne défile seule ; quand
  elles ne tiennent pas toutes (420 px au moins chacune), la barre horizontale,
  la molette horizontale ou `Maj`+molette parcourent l'ensemble. Les documents y
  sont toujours dépliés, sans toucher aux plis du mode Edit. Sélection, menu,
  renommage, clavier et glisser-déposer sont ceux de l'arbre ; l'en-tête d'une
  colonne tient la ligne du document (le sélectionner, son menu, y déposer pour
  ajouter à la fin), et un glisser près d'un bord fait défiler.
- **Edit** rend l'éditeur et la diapo tels qu'ils étaient.

En fenêtre étroite, le nom du dossier puis le texte à côté s'abrègent. À droite,
**Code: skip/run** puis, après un séparateur, les icônes avec infobulle :

- **Structure** et **Tools** affichent ou masquent la colonne de gauche et celle
  de droite.

Puis, après un séparateur :

- **Present** ouvre la présentation courante à sa première diapo, en plein écran
  dans Chromium (voir [Présenter](#présenter)).

Un clic sur l'en-tête replie Slide ou Resources, l'autre panneau de la colonne
prenant la place. Tant que leurs séparateurs n'ont pas été déplacés, la diapo
prend la largeur du centre (au plus la moitié de la hauteur) et le dock 60 % de la
colonne de droite ; ensuite les parts choisies sont gardées.

### Surfaces

Les régions se distinguent par leur luminosité, sans ombre ni décor : fond,
panneaux (structure, diapo, ressources), éditeur et dock, puis en-têtes. Les
séparateurs déplaçables sont un peu plus clairs que les autres. Les valeurs sont
des tokens de `core/ui/Config.qml`, activés par `Config.layered` que seule cette
fenêtre met à vrai : la barre ne change pas. La couleur reste réservée à la
sélection, au focus, à la syntaxe, aux états, aux blocs et aux types de fichiers.

### Statuts

La barre sous la diapo réunit :

- à gauche, l'état du rendu : **Up to date**, **Rendering**, **Outdated** (saisie
  pas encore enregistrée ou rien de compilé) ou **Error**. L'infobulle ajoute
  « code cells not run » (les avertissements sont comptés sur l'onglet) ; un clic
  ouvre le Render log. En colonne étroite, seul le point coloré reste ;
- au centre, `X / N` et la diapo précédente ou suivante du document. Les étapes
  d'un quiz sont parcourues avant de passer à la voisine ;
- à droite, les fragments et **live**.

Tant que la souris est sur Slide, les flèches **←** et **→** font comme
les boutons voisins de `X / N`, et **↑** et **↓** (`Shift` : étendre) déplacent
la sélection dans Structure. Le panneau prend alors le clavier, et le rend à
la sortie de la souris à ce qui l'avait (éditeur, arbre, terminal).

Il n'y a pas de barre d'état globale. Les informations passagères (rechargement,
import, présentation) remplacent quelques secondes le nom du document dans
l'en-tête de la fenêtre ; les échecs vont dans l'onglet **Errors** des
[diagnostics](#diagnostics), et nulle part ailleurs. **Saved** reste dans
l'en-tête de l'éditeur, l'état des sessions dans leurs onglets. Slide replié (ou
en mode Overview), l'état du rendu n'est plus visible ; les compteurs des
diagnostics le restent tant que la colonne de droite est affichée.

### Resources

À gauche, l'arborescence de `content/` en lignes compactes avec les icônes de
**Files** ; à droite, l'aperçu de la ressource désignée. Leur séparateur est
mémorisé. Un clic désigne (`Ctrl`+clic pour plusieurs), les flèches parcourent
et replient, `Entrée` ou un double-clic ouvre le fichier à l'extérieur. Tant que
la souris est sur Resources, ces touches agissent sur le panneau et `Suppr` met la
sélection à la corbeille ; à la sortie, le clavier revient à ce qui l'avait.

L'aperçu (`core/ui/FileViewer.qml`) garde le ratio et indique dimensions, format
et taille. Il montre les images (GIF et WebP animés, SVG), la première page d'un
PDF et les 200 premières lignes d'un fichier texte de 256 Kio au plus ; les
vidéos, sons et autres fichiers n'ont que leur icône.
Sous une image, un damier de deux gris du thème, limité à son emprise, montre ses
zones transparentes ; le fichier n'est pas modifié. Une page de PDF reste blanche.

Depuis l'arborescence comme depuis l'aperçu, glisser un fichier sur l'éditeur
insère le code QMD (image, vidéo, audio ou lien) avec un chemin relatif au
document ; une image reçoit `{width=100%}`, sans quoi certaines (SVG sans taille)
ne s'affichent pas sur la diapo. Des fichiers glissés depuis une
autre application sur le panneau sont copiés dans le dossier survolé (celui qui
contient le fichier survolé), sinon dans `content/image` ; le panneau est alors
encadré, le dossier visé mis en évidence, et les fichiers importés dépliés et
sélectionnés. Les dossiers eux-mêmes ne s'importent pas.

Le clic droit propose **Insert in the editor**, **Open**, puis les actions et
opérations de Files : Zed, terminal, copie du chemin ou du fichier, **Rename**
et **Trash**. Renommer ou mettre à la corbeille ne réécrit pas les références
des documents.

### Dock

Ses onglets sont les conversations d'assistant et les terminaux. `+` crée un
assistant ou un terminal (zsh dans le dossier du document) ; `×` ou un clic du
milieu ferme une session, et un terminal se renomme dans son onglet. Le dock se
redimensionne par son séparateur, prend la place au-dessus des diagnostics et se
replie jusqu'à son seul en-tête. Changer d'onglet, replier ou agrandir ne ferme
rien : conversations, texte non envoyé et processus continuent.

### Diagnostics

Au bas de la colonne de droite, identiques dans les deux modes, deux onglets :

- **Render log** : la sortie du dernier rendu, sélectionnable ;
- **Errors** : ce que l'application n'a pas pu faire (enregistrement, opération,
  fichiers, présentation, arrêt du backend, rendu en échec) et ses avertissements,
  le plus récent en haut, avec l'heure. Une répétition est comptée sur sa ligne
  (`×2`). Un rendu réussi retire les lignes de rendu de son document ; le bouton
  de l'en-tête vide la liste, qui n'est pas conservée à la fermeture.

Chaque onglet indique son nombre d'erreurs (rouge) et d'avertissements (ambre) ;
rien quand il n'y en a pas. En colonne étroite, seules les icônes et les nombres
restent. Le panneau est compact au départ, se redimensionne par son séparateur
(les deux panneaux au-dessus gardent au moins 120 px chacun) et ne se replie pas
seul. Une erreur ne change ni sa hauteur, ni l'onglet, ni la disposition. Un
clic sur l'état du rendu sous la diapo y amène le Render log.

Colonne de droite repliée, un point sur le bouton **Tools** résume les deux
onglets : rouge s'il y a au moins une erreur, ambre s'il n'y a que des
avertissements ; l'infobulle du bouton donne les nombres. Rien ne se déplie. Le
point reste tant que la ligne est là : un échec d'enregistrement demeure signalé
jusqu'à ce que la liste soit vidée, même après un enregistrement réussi.

### Ce qui est mémorisé

Dans `$XDG_STATE_HOME/quarto-workbench/quickshell/workbench/` : dossier de travail,
document et sélection, pour chaque présentation le document et la diapo quittés et
le réglage **Code**, branches ouvertes, mode Overview, largeurs et repli des
colonnes latérales, parts, repli et agrandissement des panneaux, part de
l'arborescence des ressources, type de l'onglet actif, onglet et hauteur des
diagnostics.

Les conversations et les processus ne survivent pas à la fermeture de la
fenêtre. À la réouverture, un onglet actif de type terminal relance un shell, et
un onglet assistant s'ouvre sur une conversation vide.

## Raccourcis

| Zone | Touches | Action |
|---|---|---|
| Structure | `↑` `↓` (`Shift`) | Parcourir, étendre la sélection |
| Structure | `←` `→` | Replier, déplier ; sur une diapo, précédente ou suivante comme dans Slide |
| Structure | `Entrée` | Passer dans l'éditeur |
| Structure | `Alt+↑` `Alt+↓` | Déplacer la sélection |
| Structure | `Ctrl+N`, `Ctrl+D`, `Suppr` | Nouvelle diapo, dupliquer, supprimer |
| Structure | `Ctrl+G`, `F2` | Grouper en bloc, renommer (bloc ou [titre d'une diapo](#titre-dune-diapo)) |
| Structure | glisser (`Ctrl` : copier) | Réordonner, y compris vers un autre CM |
| Éditeur | `Ctrl+F` | Rechercher et remplacer |
| Éditeur | `Ctrl+Espace` | Complétion |
| Éditeur | `Alt+Maj+→`, `Alt+Maj+←` | Étendre, réduire la sélection |
| Éditeur | `Ctrl+D` | Dupliquer la sélection (sinon la ligne) |
| Éditeur | `Ctrl+S`, `Échap` | Enregistrer tout de suite, revenir à l'arbre |
| Partout (hors champ de texte et terminal) | `Ctrl+Z`, `Ctrl+Shift+Z` ou `Ctrl+Y` | Annuler, rétablir |
| Partout | `F5` | Recompiler |
| Partout | `Ctrl+J` ou ``Ctrl+` `` | Replier ou déplier le dock |
| Partout | `Ctrl+O` | Choisir le dossier de travail |

## Structures dans la marge

Entre les numéros de ligne et le code, des crochets fins et désaturés dessinent
les structures entièrement affichées, emboîtés selon leur profondeur : bloc
pédagogique, section, diapo, div, bloc de code, commentaire de plusieurs lignes,
front matter. L'unité que le panneau affiche en entier n'a pas de crochet : sur
une diapo, pas de crochet de diapo ; sur un bloc, pas de crochet de bloc, mais
ceux de ses diapos. Les paragraphes n'apparaissent que sous le pointeur.

| Geste dans la marge | Effet |
|---|---|
| Survol d'un crochet | lignes teintées, nom après la première ligne |
| Survol à droite des crochets | paragraphe, sinon la structure la plus intérieure |
| Clic sur le crochet ou le nom | sélection de toute la structure, délimiteurs compris, sans défilement ; un second clic la désélectionne |
| Clic droit | la sélectionne, puis **Copy**, **Duplicate**, **Delete**, **Ask the assistant** |

**Sélection de structure.** Un clic dans la marge, ou l'extension au clavier à
plusieurs lignes entières, à une diapo, une section ou un bloc, ne sélectionne
pas de texte : les lignes sont peintes en bloc, de la couleur du crochet, et le
curseur reste en place. `Ctrl+C`, `Ctrl+X`, `Suppr`, `Ctrl+D` et l'assistant
agissent sur la structure. `Échap`, un clic dans le code ou un déplacement du
curseur la quittent ; une frappe la quitte et s'insère au curseur, sans rien
remplacer. Le mot, l'expression et une ligne seule restent des sélections de
texte.

Les périmètres sont ceux de la sélection syntaxique (même code) : `Alt+Maj+←`
revient à la sélection d'avant le clic. Les lignes gardent leur hauteur et le
texte son comportement ; la marge occupe une largeur fixe de cinq crochets, les
niveaux plus profonds partageant le dernier.

## Repli des structures

Le crochet de toute structure de plusieurs lignes part d'un petit triangle plein,
de sa couleur, qui la replie : bloc pédagogique, section, diapo, div, fragment,
bloc de code, commentaire, front matter. Il pointe vers le bas quand elle est
ouverte, vers la droite quand elle est repliée. Le triangle ne sert qu'à replier
et rouvrir ; le trait en dessous sélectionne, et les crochets des structures
englobantes gardent leur zone de clic. Repliée, il ne reste que la première ligne,
suivie de `⋯ N lines`, et le triangle sans trait. La mention remplace alors le
crochet : survol, clic qui sélectionne la structure, second clic qui la
désélectionne, clic droit pour le menu. Les numéros restent ceux du fichier. Le bouton à droite de
l'en-tête du panneau replie toutes les structures affichées, imbriquées comprises,
puis les rouvre toutes, comme celui de l'arborescence.

Le repli ne change que l'affichage : ni le texte, ni le fichier, ni le rendu, ni
l'historique. Une structure repliée reste entière :

- la mention `⋯ N lines` la sélectionne en entier, et la copie, la duplication, la
  suppression et l'assistant portent sur toutes ses lignes ;
- sur sa première ligne, sans sélection, `Ctrl+C`, `Ctrl+X` et `Ctrl+D`
  agissent sur toute la structure ;
- les flèches du clavier sautent les lignes cachées ; `Suppr` à la fin de la
  première ligne et `Retour arrière` après la structure la rouvrent sans rien
  effacer.

Une structure se rouvre d'elle-même quand le curseur, une sélection ou un
résultat de recherche y entre, et quand son contenu change. Si Q2 trouve une
erreur de syntaxe dans les lignes cachées après le repli, elle se rouvre aussi ;
une erreur déjà connue au repli colore la mention en rouge. Les replis sont
retrouvés au retour sur une diapo et après **Annuler**, tant que le texte de la
structure est le même et qu'il n'a pas d'erreur. Ils ne sont pas enregistrés
d'une ouverture de la fenêtre à l'autre.

Le plugin de coloration masque les lignes (`QTextBlock::setVisible`) : sans lui,
ou si Qt n'offre plus les deux méthodes qui redessinent l'éditeur, il n'y a pas
de triangles. Les diagnostics du journal de rendu ne sont pas reliés à
l'éditeur et n'ouvrent donc rien.

## Couleurs dans la source

Un petit carré précède chaque valeur `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`,
`rgb()`, `rgba()`, `hsl()` et `hsla()`, partout dans la source, code compris. Les
couleurs nommées ne sont pas traitées. Ne sont pas des couleurs : les ancres de
liens (`](#fab)`, `href`, `url()`), les identifiants d'attributs (`{#add}`), les
entités HTML, un fragment collé à un mot, les nombres courts hors d'une valeur
(`diapo #100`) et un sélecteur CSS en début de ligne (`#add {`). Q2 LSP (2.0.54)
ne propose pas `documentColor` : la détection est celle du plugin de coloration,
qui ouvre la place du carré en élargissant le caractère précédent ; en début de
ligne, le carré se loge dans la marge intérieure de l'éditeur. Le texte, le
fichier et l'historique n'en sont pas changés.

Un clic ouvre le sélecteur partagé du shell (`core/ui/ColorPicker.qml`) : carré
saturation et luminosité, teinte, transparence, valeur à saisir et pipette
(`hyprpicker`, qui garde la transparence). **Apply** (`Entrée`) remplace la seule
valeur, dans sa notation d'origine, ou dans celle tapée dans le champ, en une
étape d'annulation distincte de la frappe qui précède. **Cancel**, `Échap` ou un
clic à côté ne changent rien, sélections comprises. Appliquer quitte une
sélection de structure, comme toute modification.

## Place pour écrire sous chaque diapo

Après le dernier contenu de chaque diapo affichée, l'éditeur garde l'équivalent de
trois lignes vides où cliquer et écrire directement. Elles sont
**virtuelles** : rien n'est ajouté au fichier tant qu'on n'y saisit rien. Écrire
sur l'une d'elles matérialise cette ligne et les vides au-dessus ; la place se
reconstitue en dessous. Les lignes vides que le fichier avait déjà comptent dans
les trois et sont conservées.

- Leur numéro est celui qu'elles auraient une fois écrites. Les
  autres lignes gardent le numéro qu'elles ont dans le fichier : quand plusieurs
  diapos sont affichées, les mêmes numéros peuvent donc reparaître juste après.
- Les crochets et le bloc de sélection d'une diapo ou d'une section couvrent ces
  lignes. Copier, couper et dupliquer ne les emportent pas.
- Dans une diapo masquée, la place est avant le `-->` qui ferme ; dans un quiz,
  avant le `:::` qui ferme sa dernière réponse : ce qu'on y écrit reste dans la
  diapo.
- Des lignes vides laissées en fin de diapo ne sont pas enregistrées, y compris
  celles tapées avec `Entrée` sans rien écrire ensuite.
- Une diapo créée en tapant son titre dans l'éditeur ne rend pas sa place à la
  diapo précédente avant le prochain affichage de la sélection.

## Sélection syntaxique

`Alt+Maj+→` étend la sélection au niveau suivant qui la contient, `Alt+Maj+←`
repasse exactement par les niveaux précédents. La pile est oubliée dès que la
sélection est changée autrement ou que le texte est modifié.

Mot → expression → ligne de code ou élément de liste → paragraphe →
construction (bloc de code, div, commentaire : intérieur, puis avec ses
délimiteurs) → diapo → section → bloc pédagogique, marqueurs compris. Les
niveaux absents à cet endroit sont sautés.

Quand le niveau dépasse les lignes affichées, la frappe est enregistrée et la
vue s'élargit à la diapo ou au bloc ; elle reste large à la réduction.

La sélection se copie comme un texte. Si c'est une diapo, une section ou un
bloc, `Ctrl+D` et `Suppr` passent par les opérations de la structure ; sinon ils
agissent sur le texte. La portée **Selection** de l'assistant désigne le texte
sélectionné quand il y en a un (une proposition ne remplace que lui), et à
défaut les éléments choisis dans la structure.

**D'où viennent les niveaux.** `q2 lsp` (2.0.54) n'offre ni
`textDocument/selectionRange` ni `foldingRange`, et son plan ne couvre que des
lignes de titre ; `q2 render --to json` exige un Pandoc plus récent que celui de
la machine. Workbench combine donc, sans nouveau parseur :

- les jetons sémantiques de Q2 (mot-clé, chaîne, URL, attribut, ponctuation
  d'emphase…) ;
- les paires de parenthèses, crochets, accolades, guillemets et accents graves,
  que ces jetons ne délimitent pas tous ;
- les blocs de code, divs et commentaires déjà suivis par `qmd.py`, et son arbre
  des diapos, sections et blocs.

Limites : dans une cellule de code, pas de niveau d'expression au-delà des
jetons et des paires ; une emphase que Q2 ne signale pas (`***ainsi***`) passe
du mot au paragraphe ; un lien n'est saisi en entier que sur la forme
`[texte](cible){attributs}`.

## Blocs

L'arbre présente la diapo d'ouverture (la diapo de titre du YAML, sinon la
première diapo) comme un bloc **Cover**. Rien n'est écrit dans le fichier ; si
une autre diapo passe en tête, c'est elle qui devient la couverture.

Un bloc est une paire de commentaires, invisible au rendu et lisible dans Zed :

```markdown
<!-- BLOC: Introduction -->

## Première diapo

<!-- /BLOC -->
```

Les blocs s'imbriquent et sont facultatifs (`BLOCK` est aussi lu). Q2 ajoute une
diapo vide pour tout commentaire placé avant le premier titre : l'application
refuse de grouper ou déplacer lorsqu'elle devrait en écrire un à cet endroit, et
signale le cas lorsqu'une autre opération l'y amène.

## Titre d'une diapo

```markdown
## Titre affiché sur la diapo
<!-- title: Titre dans Structure -->
```

Ce commentaire, en tête de diapo, donne le nom affiché par **Structure** ; il ne
change rien au rendu. Sans lui, ou s'il est vide, le titre vient comme avant du
titre Markdown ou du contenu.

- Le titre se saisit sur place. En haut du code, comme dans Knowledge, un bouton
  apparaît au survol du titre (un double-clic sur le titre convient aussi) ; dans
  **Structure**, **F2**, **Rename** ou un clic sur le titre de la ligne déjà
  sélectionnée. `Entrée` ou quitter le champ valide, `Échap` annule. Les blocs se
  renomment de la même façon.
- Le commentaire est créé ou modifié ; le titre Markdown n'est pas touché (il se
  modifie dans le code). Un nom vide retire le commentaire.
- Workbench l'écrit sous le titre, sous le `---`, ou avant le contenu d'une diapo
  sans l'un ni l'autre. Écrit à la main juste au-dessus
  du titre, il est lu aussi, sauf pour la première diapo du document, où un
  commentaire placé là ajoute une diapo vide.
- Déplacer, dupliquer, copier, supprimer ou masquer la diapo l'emporte avec elle.
- Une nouvelle diapo (`Ctrl+N`, complétion **New slide**) et le snippet `BLOC`
  l'ajoutent vide, à remplir.
- Un quiz Teaching (`## Question` suivi de `::: {.quiz}`) est une diapo comme
  les autres : il se déplace, se duplique, se masque et se replie en entier.
- Une diapo source qui en rend plusieurs (aujourd'hui le quiz) se déplie dans
  **Structure** (`▶`, ou `→`) en **Question** et **Answer**, chacune avec sa
  miniature ; repliée par défaut. Choisir un enfant montre sa diapo et place le
  curseur sur sa source. Toute opération faite sur un enfant (déplacer,
  dupliquer, supprimer, masquer, glisser) porte sur le quiz entier.
- L'aperçu suit le curseur : un bloc `.answer` montre sa réponse, le reste la
  question. **‹ ›** passent d'une diapo à l'autre ; **Fragment − +** restent dans
  la diapo affichée. Les parties sont décrites par `parts_of` (`qmd.py`).

Aucun cours existant n'est modifié sans renommage.

## Masquer une diapo

Au clic droit dans la structure, **Hide slide** met la diapo entière en
commentaire, et **Show slide** la rétablit (sur une sélection, un bloc ou une
section : toutes leurs diapos). Une diapo masquée reste dans l'arbre, en
italique, et n'est plus rendue.

```markdown
<!--
## Diapo masquée

<!~~ ses commentaires ~~>
-->
```

Les commentaires HTML ne s'imbriquant pas, `<!--` et `-->` à l'intérieur
(y compris les flèches `-->` d'un schéma) deviennent `<!~~` et `~~>`, puis sont
rétablis à l'affichage. Une diapo sans titre ni `---` en reçoit un. Un
commentaire écrit à la main sous la même forme (`<!--` et `-->` seuls sur leur
ligne, titre en tête) est lui aussi reconnu comme diapo masquée. La première
diapo du fichier ne peut pas être masquée : Q2 ajouterait une diapo vide.

## Écriture et récupération

- La frappe est enregistrée après 600 ms d'inactivité, de façon atomique
  (fichier temporaire, `fsync`, remplacement).
- Ce qui est demandé pendant un enregistrement (opération, annulation, autre
  vue) est exécuté après lui, dans l'ordre, sur la sélection du moment de la
  demande.
- Une modification externe est relue. Si elle touche les lignes en cours
  d'édition, rien n'est écrasé : un bandeau propose de copier le texte saisi ou
  de recharger le fichier, une copie de récupération est conservée sous
  `$XDG_STATE_HOME/quarto-workbench/quickshell/workbench/recovery/`, et l'éditeur
  n'accepte plus de saisie jusqu'au rechargement.
- Une écriture sur plusieurs fichiers aboutit entièrement ou est défaite. Le
  fichier qui gagne du texte est écrit en premier : si la machine s'arrête entre
  deux écritures, un transfert laisse les diapos en double, jamais nulle part.
  Il n'y a pas de journal de reprise.
- Si le backend s'arrête, il est relancé (trois fois au plus) et la saisie non
  enregistrée est écrite. L'historique d'annulation est alors perdu.
- L'historique couvre la frappe et les opérations structurelles, y compris sur
  plusieurs fichiers ; l'application d'une proposition de l'assistant est une
  étape à part. Il refuse d'écraser une modification externe et ne survit pas à
  la fermeture de la fenêtre.
- Un transfert entre documents copie les fichiers référencés sans écraser
  (suffixe `-2`), réécrit les chemins et complète au besoin `resources:` dans
  `_quarto.yml`. Les références introuvables sont signalées.

### Quand une opération structurelle est refusée

Une opération déplace des plages de lignes. Elle est refusée, avec la ligne en
cause, plutôt que de risquer d'emporter autre chose que les diapos choisies :

- un bloc de code, un commentaire ou une formule `$$` n'est jamais fermé ;
- du texte suit un `<!-- /BLOC -->` sans titre ni `---` ;
- une nouvelle diapo resterait à l'intérieur d'un div non fermé ;
- le résultat ne contiendrait pas exactement les diapos attendues.

La frappe dans l'éditeur n'est jamais refusée pour ces raisons.

## Rendu et vignettes

Le projet est compilé par `q2` dans une copie sous
`$XDG_CACHE_HOME/quarto-workbench/`, puis capturé par un Chromium sans
fenêtre. Rien n'est écrit dans le cours par le rendu. La sélection et les diapos
visibles sont capturées en priorité ; après une erreur, les dernières vignettes
valides restent affichées. Les cellules de code ne sont pas exécutées par
défaut (bascule **Code: skip/run** de la barre d'outils). Le bouton « live » de
l'aperçu, ou un double-clic, ouvre la diapo dans une fenêtre
Chromium interactive.

Une capture montre la diapo établie : les transitions sont coupées et les effets
dessinés par-dessus la page, comme les confettis, n'y figurent pas. Une diapo
avec vidéo, `iframe` ou canevas a un court délai en plus. Les vignettes déjà en
cache restent telles quelles jusqu'à ce que leur diapo change.

## Présenter

**Present** enregistre la saisie en cours, puis ouvre le dernier rendu s'il
correspond au document et au réglage **Code**. Sinon il compile d'abord et ouvre
dès que le rendu est prêt. Si la compilation échoue, ou si un autre document est
ouvert entre-temps, rien n'est lancé et un message le dit. La disposition et la
sélection ne changent pas. La fenêtre a son propre profil Chromium (`present`) ;
celle d'une présentation précédente, encore ouverte, est fermée avant. Comme pour
l'état du rendu, une image ou un style modifié seul ne périme pas le rendu :
recompiler avec `F5`.

## Assistant

Il réutilise les connexions Claude et Codex du compte. Les onglets partagent le
fournisseur et le modèle choisis, et traitent une seule demande à la fois. La portée choisie (**Slide**,
**Selection**, **Block** ou **Lecture**, le document entier) accompagne la demande,
avec le nom des ressources sélectionnées (une image unique est jointe). Une proposition
s'applique après relecture (**Review changes**), par la même écriture protégée
que la frappe. Une sélection non contiguë ou une source de plus d'environ 15 Ko
donne une réponse sans proposition.

## Installation

```sh
./install          # ou current/install, depuis une version déjà installée
./install --check  # lecture seule
```

Arch Linux uniquement, sous le compte utilisateur, jamais avec `sudo`. Le script :

1. vérifie les paquets système de [`packages.arch`](../packages.arch) et, s'il en manque, affiche la commande
   `sudo pacman -S --needed …` puis s'arrête ;
2. copie l'application dans `$XDG_DATA_HOME/quarto-workbench/releases/<empreinte>` ;
3. compile depuis cette copie les deux plugins natifs (coloration, `QMLTermWidget` patché) et vérifie que
   Quickshell les charge. Le premier passage télécharge les sources épinglées de qmltermwidget ;
4. copie les données de l'ancien Workbench des dotfiles (voir ci-dessous) ;
5. bascule le lien `current` vers cette copie et lie `~/.local/bin/quarto-workbench` et l'entrée du lanceur.

L'environnement installé ne dépend pas des sources : elles peuvent être déplacées ou supprimées. Un échec avant
l'étape 5 laisse la version précédente en service, et une version antérieure est conservée.

`q2` (Quarto 2) n'est pas installé par Workbench : c'est un programme du poste, que les dotfiles ou sa
[release officielle](https://github.com/quarto-dev/q2/releases) fournissent. Workbench a été qualifié avec la 2.0.54.

Après une mise à jour de Qt ou de Quickshell, `./install --check` échoue : relancer
`$XDG_DATA_HOME/quarto-workbench/current/install` recompile les plugins. La compatibilité de Quickshell avec Qt
(reconstruction du paquet) n'est pas gérée ici.

`claude`, `codex`, Zed et `kitty` restent des programmes du compte.

### Emplacements

| Contenu | Chemin |
|---|---|
| Réglages de l'assistant | `$XDG_CONFIG_HOME/quarto-workbench/ai/settings.json` |
| État, récupération, choix du fournisseur, favoris | `$XDG_STATE_HOME/quarto-workbench/` |
| Rendus, vignettes, profils Chromium, journal de compilation | `$XDG_CACHE_HOME/quarto-workbench/` |
| Application installée, plugins compilés | `$XDG_DATA_HOME/quarto-workbench/{releases,current,plugins}` |

Les connexions Claude et Codex (`~/.claude`, `~/.codex`) sont celles du compte.

**Exception : le verrou des opérations de fichiers.** Les opérations longues de
l'explorateur gardent `$XDG_RUNTIME_DIR/dotfiles/files-operations/`, celui de la
barre des dotfiles, pour qu'une seule longue opération de fichiers tourne à la
fois sur le compte. À renommer quand la barre n'aura plus à être protégée. Leur
journal persistant est, lui, propre à Workbench : la barre ne reprend plus
l'affichage d'une opération lancée ici.

Quelques noms hérités restent identiques pour l'interopérabilité avec Files et
Nemo : marqueurs `.dotfiles-partial-*` des copies en cours, type
presse-papiers Proton Drive, montage d'archives par `dotfiles-archive` s'il est
présent. Les modules `Dotfiles.Workbench` et `dotfiles_paths` gardent aussi leur
nom pour laisser les imports inchangés.

### Données de l'ancien Workbench

`install` **copie** sans rien supprimer ni écraser : `state.json`, les réglages
et choix de l'assistant, `files.json` (favoris et tri) à la première
installation ; les copies `recovery/` à chaque passage. Ensuite les deux jeux de
données vivent séparément.

## Snippets

Un préfixe suivi de **Tab** s'étend, à l'indentation de la ligne.

| Préfixe | Expansion |
|---|---|
| `frag`, `fit`, `bloc` | div `.fragment`, `.r-fit-text`, ou classe à saisir |
| `python` | bloc de code `{python}` |
| `comment` | commentaire `<!-- -->`, le curseur à l'intérieur |
| `cols` | deux colonnes et leurs largeurs |
| `column` | deux colonnes à 50 %, le curseur passant de l'une à l'autre |
| `image`, `header`, `BLOC`, `/BLOC` | image, front matter, ouverture et fin de bloc |
| `chrono`, `space`, `tab`, `gap` | shortcodes avec une valeur |
| `=`, `-`, `+`, `$`, `->` | shortcodes `equal`, `minus`, `plus`, `dollar`, `arrow` |
| `p`, `s` | `{}` et `[]`, curseur à l'intérieur |

- **Tab** passe au champ suivant, **Maj+Tab** au précédent. **Échap**, ou un
  déplacement hors du champ, termine la saisie guidée.
- Un préfixe fait de lettres ne s'étend pas au bout d'un mot plus long ; un
  symbole doit être seul ou précédé d'une espace.
- Dans un champ sans valeur par défaut (le corps d'une colonne), un préfixe
  s'étend d'abord ; les champs extérieurs restants suivent.
- Une liste de complétion ouverte garde la priorité sur Tab. Sans préfixe ni
  champ, Tab indente.
- L'expansion est une étape d'annulation distincte : **Ctrl+Z** rend le préfixe
  tapé. Comme toute annulation, il replace le curseur au début de la sélection.

Les définitions sont dans `src/workbench/snippets.json`, relu à chaque
modification : `"prefix"` et `"body"` (une ligne par élément), avec `${1:défaut}`
et `$1` pour les champs, `$0` pour le dernier, un même numéro pour un champ
recopié et `\\$` pour un dollar (écrit dans le JSON). Elles ont été reprises
de l'extension Zed le 24 décembre 2026 et évoluent désormais à part.

`BLOC` insère `<!-- BLOC -->`, sans nom : Workbench ne reconnaît un bloc que sous
la forme `<!-- BLOC: nom -->`.

## Coloration de la source

La syntaxe est celle de Quarto 2 : un processus `q2 lsp` persistant, lancé par le
backend, fournit les tokens et `QmdHighlighter` les peint. Workbench n'a pas de
grammaire QMD pour la coloration.

- Le document entier est analysé, avec le contenu de l'éditeur à la place des
  lignes affichées : une sélection garde son contexte (bloc de code, div,
  commentaire, front matter).
- La demande part 80 ms après la frappe, sans bloquer l'interface ; seule la
  réponse au texte encore affiché est appliquée.
- Une erreur de syntaxe arrête l'analyse de Q2 à sa ligne. À partir de là, chaque
  ligne garde ses couleurs tant que son texte porte encore ces positions, y
  compris après insertion ou suppression de lignes. Une erreur située avant la
  sélection fait analyser la sélection seule.
- Deux règles locales complètent Q2 : marqueurs `BLOC` et commentaires HTML,
  même non fermés.
- Les couleurs sont celles du thème Bulle de Zed (tokens `syntax*` de
  `Config.qml`, comparés au thème par les tests) ; les marqueurs de bloc restent
  dorés. Les catégories sont celles de Q2 : dans le code embarqué, elles peuvent
  différer de celles que Zed obtient avec ses propres grammaires.
- Si `q2 lsp` ne répond pas, un message le signale et seules les deux règles
  restent. Après trois échecs de suite, il n'est plus relancé avant la
  réouverture de la fenêtre.

Ne sont pas colorés par Q2 : le texte courant, les tableaux, les `:::` (hors
attributs, comme dans Zed) et le code C, C++, GLSL ou LaTeX.

Différences restantes avec Zed, faute de tokens plus fins dans `q2 lsp` (2.0.54) :

| Construction | Zed | Workbench |
|---|---|---|
| `{{<` et `>}}` | bleu | vert, comme le nom |
| Arguments d'un shortcode | chaînes en bleu, nombres en magenta | vert : le shortcode est un seul token |
| Texte d'un span `[…]{.classe}` | bleu | couleur du texte |
| Clé, valeur et identifiant d'un attribut | teintes distinctes | lavande, un seul token |
| Appel de méthode Python (`plt.show`) | vert | lavande |

Elles ne sont pas compensées par des règles locales.

## Réactivité

Trois règles tiennent l'éditeur immédiat sur un document d'un millier de lignes.
Les respecter en le modifiant.

- **Le plugin ne signale le texte qu'une fois** par coloration ou par repli (un
  seul bloc d'édition). Signalé ligne par ligne, l'éditeur reparcourait tout le
  document autant de fois, et la fenêtre gelait une vingtaine de secondes.
- **Lire `field.text` copie tout le document** : le lire une fois, jamais dans une
  boucle sur les lignes, les structures ou les replis.
- **Faire défiler ne replace rien** : seuls les numéros de ligne changent. Les
  guides n'ont de délégués que près de l'écran.

Mesures du 24 décembre 2026, fenêtre hors écran avec rendu logiciel, sur une
copie des CM Big Data (CM1 anglais, 1 148 lignes). Plus long gel du thread
graphique, avant → après :

| Interaction | Avant | Après |
|---|---|---|
| Diapo → fichier entier | 21 s | 65 ms |
| Changement de document, fichier entier | 18 à 31 s | 70 ms |
| Tout replier | 12 s | 22 ms |
| Quitter un fichier replié, puis y revenir | 6 s et 30 s | 20 et 70 ms |
| Saisie, fichier replié | 13 s | 23 ms |
| Saisie continue, fichier entier | 170 ms | moins de 16 ms |
| Défilement, fichier entier | 32 ms | moins de 16 ms |

Sur tout le scénario, le processus de la fenêtre passe de 245 s à 7 s de CPU et
de 427 à 187 Mo. L'ouverture d'un dossier (0,6 s) et la navigation entre diapos
étaient déjà immédiates et le restent. Le backend (analyse 1 ms, structures 2 ms,
coloration 20 ms) et `q2` (60 ms) tournent hors du thread graphique. Une capture
de vignette passe de 260 à 116 ms : un CM de 92 diapos se capture en 10 s au lieu
de 24.

Après la consolidation (même machine, fenêtre hors écran, copie des cinq CM),
plus long gel avant → après : fichier entier 66 → 65 ms, tout replier 30 → 20 ms,
tout déplier 41 → 37 ms, saisie 16 → 20 ms, saisie fichier replié 38 → 43 ms,
changement de document 54 à 76 → 54 à 80 ms. Tout reste sous 100 ms.

## Limites

- Pas d'aperçu interactif intégré à la fenêtre (Qt WebEngine indisponible).
- Les références à des fichiers hors du projet Quarto ne sont pas suivies par la
  copie de rendu.
- Sans `qt6-imageformats`, les vignettes sont en JPEG au lieu de WebP.
- Le repli s'appuie sur deux méthodes internes de `TextEdit` (Qt 6.12), appelées
  par leur nom. Si une mise à jour de Qt les retire, le repli disparaît sans
  autre effet, et le scénario `folding` du banc échoue.
- Le modèle structurel ne lit que ce qu'il faut pour découper les diapos. Il a
  été confronté à `q2` 2.0.54 ; après une mise à jour de `q2`, l'avertissement
  « could not be matched » signale un écart.
- `slide-level` est lu dans le document puis dans `_quarto.yml`, pas dans
  `_metadata.yml` ni dans un profil.
- Sans le plugin publié, la source n'est ni colorée, ni décorée, ni repliable ;
  la sélection syntaxique, elle, reste complète. Après une mise à jour du
  plugin, `./install` doit le recompiler avant la réouverture de la fenêtre.
- L'aperçu des ressources ne lit ni vidéo ni son. Un PDF demande
  `qt6-webengine`, vérifié par `./install`.

## Validation

Tests, depuis la racine du dépôt :

```sh
python3 -B tests/test_workbench.py
python3 -B tests/integration/workbench/run.py [--plugins <chemin d'import QML>] [captures]
python3 -B -m unittest discover -s tests -p 'test_ai_*.py'
python3 -B -m unittest discover -s tests/files
node tests/test_context.mjs
tests/install.sh
```

`--plugins` reçoit le chemin d'import que `./install` produit
(`<build>/terminal-resources:<build>/qml`). Sans lui, les scénarios de couleurs,
de repli et de terminal ne tournent pas : ce n'est pas une qualification.

Le second exerce aussi le sélecteur de dossier à côté de l'explorateur de la barre,
lancé dans un processus distinct : navigation, filtre, sélection et défilement
séparés, `Cancel`, `Échap`, `Open`, et `files.json` inchangé par le sélecteur.

À vérifier en session : le sélecteur et le panneau Files de la barre ouverts en même
temps, la prise et le retour du clavier.

Le premier couvre l'analyse du QMD, les opérations structurelles, les fichiers,
les conflits d'écriture, l'alignement avec le deck et les tokens de syntaxe
(avec `q2 lsp` s'il est installé). Avec `--plugins`, le second vérifie aussi les
couleurs peintes dans l'éditeur pendant les erreurs, insertions et suppressions, les
carrés de couleur et le repli des structures. Le second exécute la
fenêtre hors écran avec `q2` et Chromium réels sur un cours synthétique :
vignettes, enregistrement, annulation, déplacements (clavier, souris simulée,
entre documents avec image), complétion,
place d'écriture sous les diapos (fichier inchangé sans saisie), ressources, proposition d'assistant,
modification externe, erreur de compilation et restauration de session. La
barre sous la diapo (états, navigation, largeur étroite), la
disposition (proportions initiales, commandes sous l'image,
mémorisation), le dock
et les colonnes (repli, agrandissement, séparateurs, et dans Resources, séparateur, aperçus PNG, SVG, GIF,
PDF et CSV, glisser vers l'éditeur, menu, renommage et corbeille) sont aussi pilotés à la souris (séparateurs, en-têtes,
onglets, menu `+`, fermeture), avec deux shells réels si `--plugins` contient
`QMLTermWidget`, chemin donné par `quickshell_plugin_imports`. La frappe dans le
champ de renommage n'atteint pas une fenêtre hors écran : elle n'est pas couverte.

Sur des copies des cours Big Data : correspondance diapos/deck du CM1,
déplacements aléatoires sur cinq CM, transfert d'images entre CM1 et CM2, 80
transferts entre CM annulés puis rétablis à l'identique, aucune suppression
refusée sur leurs 374 diapos. Ces mesures datent du 24 décembre 2026.

Coloration (24 décembre 2026), en lecture seule sur les cinq cours Big Data : les
374 diapos analysées une par une, positions valides, 15 à 21 ms en médiane (26 ms
au plus). Dans la fenêtre hors écran, sur une copie du CM3 (1 126 lignes) : bloc
Python en sélection partielle, délimiteurs non fermés, lignes insérées et
supprimées pendant l'erreur, sans couleur perdue. Dans un tableau ou une
citation, Q2 signale l'erreur en fin de bloc : au pire une ligne reste
temporairement sans couleur.

### Qualification de l'extraction (24 décembre 2026)

Sur un clone, dans un bac à sable Bubblewrap où tout `/home` est masqué (ni les
dotfiles, ni leurs caches), avec un `HOME` vide et `q2` absent du `PATH` :

- `./install` : téléchargement et contrôle de `q2`, compilation et chargement
  des deux plugins ;
- 68 tests purs, 51 tests de l'assistant (1 ignoré : classeur XLS non fourni),
  64 tests des fichiers, contexte de l'assistant ;
- scénario d'interface complet avec les plugins (couleurs, repli, deux shells) ;
- lanceur : état migré rouvert et rendu, double lancement refusé, plugin périmé
  signalé ;
- `tests/install.sh` : relance sans effet, migration sans perte ni écrasement,
  compilation en échec, fichier étranger, paquets manquants (simulés).

Captures comparées à celles du commit source : identiques hors noms temporaires
aléatoires et un bandeau temporaire, émis par les deux versions au même moment
du scénario. La référence elle-même n'est verte qu'avec un plugin recompilé
depuis ce commit.

Écarts volontaires avec la source : chemins propres à l'application ; lanceur qui
signale des plugins périmés ; lecteur de tableurs isolé réparé. Les tests de la
barre seule (import Agenda, Knowledge, Proton Drive) n'ont pas été repris.

Le système et ses paquets étaient ceux de la machine : une installation d'Arch
neuve n'a pas été essayée. Les cours réels n'ont pas été rejoués.

### Vérifications en session graphique

- Souris, clavier et pavé tactile réels sous Hyprland, mosaïque,
  redimensionnement, glisser-déposer depuis un gestionnaire de fichiers.
- Réactivité sur l'écran réel : fichier entier, saisie soutenue, défilement.
- Apparence comparée à l'ancien Workbench, disposition 20/43/37.
- Saisie dans les terminaux et dans le nom d'un onglet.
- Connexion des assistants et une question réelle à chacun.
- Pipette, **Present**, **Open in terminal**, **Open in Zed**.

## Publier une version

Les machines consomment uniquement la dernière release GitHub stable (ni brouillon ni préversion) : pousser sur `main`
ne distribue rien. Il faut `gh` authentifié sur le poste de publication.

```sh
git push origin main
scripts/release.sh vX.Y.Z                      # notes générées par GitHub
scripts/release.sh vX.Y.Z --notes "Résumé."    # ou --notes-file FICHIER
```

Le script exige un `main` propre et identique à `origin/main`, refuse un tag déjà placé ailleurs, lance
`tests/install.sh`, construit `dist/quarto-workbench.tar.gz` depuis ce commit puis crée la release et son tag. Pour corriger
une release publiée, publier une version supérieure sans déplacer le tag.

Contrat de l'archive : un dossier `quarto-workbench/` contenant `install` (copie tout sous `$XDG_DATA_HOME/quarto-workbench/` et bascule
`current`, sans dépendre des sources), `install --check` (lecture seule) et, au besoin, `packages.arch`.
