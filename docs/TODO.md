# TODO — Fichiers : dépôt prioritaire + module « Réduire » (Shrinker)

Source : prototype web Shrinky (compression d'une image / d'un PDF jusqu'à une taille cible, 100 % local).
Statut : **correctif fait** ; feature **en attente de validation** (maquette animée brag + ce plan).

- [x] **0. Correctif : un fichier glissé ouvre toujours l'onglet Fichiers.**
  Cause : `open()` réimposait l'onglet prioritaire (épingle/auto) *après* `tab = .bac`. → `open(on:)`.
  Le moniteur de glisser ne réagit plus qu'à un vrai glisser de fichier (presse-papiers de drag modifié
  depuis le clic + `fileURL`), plus aux fenêtres déplacées. Panneau déjà ouvert sur un autre onglet →
  bascule sur Fichiers. Même bug corrigé pour la fin de phase Pomodoro (`open(on: .pomodoro)`).
  Tests : `NotchShellOpenTests` (17) — `open(on:)`, routage du glisser selon l'état et la position
  (`fileDragMoved(to:)`), détection d'un vrai glisser de fichier (`EventMonitors.isFileDrag`).
  Vérifiés par mutation : l'ancien comportement fait échouer 5 tests. Suite complète : 59 verts
  (lancer avec `arch -arm64 xcrun xctest .build/out/Products/Debug/CubbyTests.xctest` après
  `swift build --build-tests` : `swift test` ne charge pas le bundle arm64 sur cette machine).
  Reste : essai réel par Noah (glisser un fichier avec un onglet épinglé).
- [x] **1. Moteur `Files/Shrinker.swift` (logique pure + tests).**
  - `ShrinkSearch.fit(target:encode:)` : paliers d'échelle × dichotomie sur la qualité (comme Shrinky).
  - Images : ImageIO (miniature à l'échelle + orientation EXIF, alpha aplati sur blanc, JPEG) ;
    métadonnées (GPS…) non recopiées.
  - PDF : **filtre Quartz paramétré** (celui d'Aperçu → « Réduire la taille du fichier ») piloté par la
    même recherche → texte gardé ; repli : pages recomposées en images. Les options d'écriture de PDFKit
    (`saveImagesAsJPEG`, `optimizeImagesForScreen`) ne réduisent rien : mesuré, abandonné.
  - Sortie : `~/Downloads/<nom>-compresse.<ext>`, suffixe « 2 », « 3 »… jamais d'écrasement.
- [x] **2. `ShrinkModel`** : cible mémorisée (200 Ko · 500 Ko · 1 Mo · 2 Mo · 5 Mo, décimal comme le Finder),
  file sérielle hors du fil principal, résultat déposé dans le bac après une courte tenue d'affichage.
- [x] **3. Zone scindée** (`Tabs/BacDropZone.swift`) : un `DropDelegate`, côté = séparateur courant
  (hystérésis 40–60 %), sélecteur de taille cible dans l'onglet.
- [x] **4. Animations** : aimant (60/40, halo, icône penchée, pointillés convergents, point de chute
  attiré — remplace la vignette attirée de la maquette : l'image de glisser appartient à macOS),
  bac qui avale + onde, vignette pressée + anneau + pastille. `accessibilityReduceMotion` respecté.
- [x] **4b. Retour haptique** : essayé (`.alignment` / `.levelChange`), imperceptible en vrai pendant un
  glisser venu du Finder → retiré à la demande de Noah.
- [x] **4c. Bouton « Réduire »** au survol d'une puce (+ clic droit), résultat inséré juste après.
- [x] **5. Vérification** : tests, build, essai du moteur sur de vrais fichiers, captures hors écran.
- [x] **6. Essai réel par Noah** (validé : « c'est parfait », sauf l'haptique) : glisser une image / un PDF sur Bac puis sur Réduire, bouton « Réduire »
  au survol d'une puce, glisser une puce vers le Finder (ne doit plus déclencher la zone scindée).

### Review
- Tests : **115 verts** (`swift build --build-tests && arch -arm64 xcrun xctest .build/out/Products/Debug/CubbyTests.xctest`).
  Nouveaux : `ShrinkerTests` (26), `ShrinkModelTests` (17), `BacDropZoneTests` (15), `NotchShellOpenTests` (17).
- Vrais fichiers : HEIC 26,3 Mo → 497 Ko (1,2 s) ; PDF 11 p. 2,7 Mo → 500 Ko texte gardé (5,1 s) ;
  PDF 18 p. 4,8 Mo → 885 Ko texte gardé (6,5 s), → 198 Ko rastérisé (8,1 s).
- Captures hors écran (`ImageRenderer`) : `.claude/screenshots/playwright/shrink/` — chevauchement
  point de chute / sous-titre trouvé et corrigé.
- Relecture indépendante → corrigé : zone qui pouvait rester ouverte après dépôt, glisser d'une puce
  vers l'extérieur pris pour un dépôt, mémoire des PDF longs (budget 60 Mpx) et images énormes
  (8000 px), annulation, aperçu orphelin, qualité JPEG trop basse (échelle d'abord, q ≥ 0,5),
  résultat plus lourd que l'original (« Impossible de réduire davantage »), texte PDF perdu signalé,
  stat disque par rendu, message unique pour un dépôt mixte, SVG exclu.
  Assumé : un résultat terminé après « Vider » revient dans le bac (travail demandé, pas perdu).
- Pièges rencontrés : options d'écriture PDFKit sans effet (→ filtre Quartz) ; un seul tracé géant de
  segments croisés est pathologique à rastériser (fixture de test remplacée).
- Essai réel par Noah sur la build de dev : tout validé ; retour haptique jamais ressenti → retiré.

# TODO — landing : style inspiré de raycast.com (lots 1 + 2)

Décisions validées : lots 1 et 2 ; CSS commun extrait dans `docs/site.css` (EN et FR ne gardent que le HTML/JS).
Règles : lumière seulement depuis l'encoche / le haut, seule l'encoche bouge, ambre = unique accent, pas de mono.

- [x] **0. Captures « avant »** (1280 / 390, FR) dans `.claude/screenshots/playwright/`.
- [x] **1. `docs/site.css`** — extraire le `<style>` commun, tokens (`--dim`, `--amber-glow`, `--hl`, rayons, `--ease-out`), CSS mort supprimé, `:focus-visible` / `::selection` ambre, `theme-color`, reduced-motion unifié.
- [x] **2. Boutons façon touche** — `.btn-primary`, `.btn-ghost`, contrôles de la démo (`:active` enfoncé), icônes dans le closing.
- [x] **3. Surfaces** — hairline interne sur `.card` / `.step` / `.note`, filets fondus sur `.claims`, bordure dégradée du closing.
- [x] **4. Hero** — entrée échelonnée courte (h1 fixe), éclat unique autour du badge (`@property`).
- [x] **5. CTA plateforme** — non-Mac → « Cubby est fait pour Mac ».
- [x] **6. Install & hint** — fil d'Ariane des Réglages façon macOS, « Touchez » sous `hover:none`.
- [x] **7. Textes** — eyebrow ambre, « zénith de widgets » corrigé.
- [x] **8. Stage MacBook** — bezel autour de `.stage`, cône de lumière depuis l'encoche, `is-lit` à l'ouverture.
- [x] **9. Closing mascotte** — encoche SVG avec yeux, clignement + allumage à l'entrée dans l'écran.
- [x] **10. Légende cliquable** — 3 boutons sous le stage qui ouvrent l'onglet correspondant.
- [x] **11. Vérification** — captures après (1280 / 390, reduced-motion), console sans erreur, démo fonctionnelle, EN = FR. Reste : passage Safari/WebKit (non testé).

### Review
- Chromium : FR/EN à 1280, 390 et 320–660 px (panneau ouvert dans le stage à toutes les largeurs), reduced-motion, tactile émulé, clavier ; console et réseau propres.
- Corrigé après revue : contraste `--dim`/hint, `inert` sur le panneau fermé, paliers `--s` sous 405 px, hint centré, légende au clic seulement (le focus clavier ne change plus d'onglet, WCAG 3.2.1).
- Captures avant/après : `.claude/screenshots/playwright/landing-before-*` / `landing-after-*`.
- **Non vérifié** : Safari/WebKit (`@property`, masque de l'éclat du badge, `inert`, soulignement de la légende).

# TODO — épingles qui ne masquent plus la barre de menus

Constat : avec une épingle active, les oreilles noires (~41 pt de chaque côté de l'encoche) recouvrent
des menus d'app (ex. « Window » de WebStorm, renvoyé à droite de l'encoche par macOS) et des icônes de statut.
Décision validée : **détection automatique via l'API Accessibilité** ; sans autorisation → épingles au survol seulement.

- [x] **1. Logique pure + tests** — `MenuBarLayout.earsBlocked` : chevauchement oreilles / menus / icônes
  (les icônes à gauche de l'encoche sont celles que macOS masque en débordement → ignorées).
- [x] **2. Sonde AX** — `MenuBarProbe` : lit en tâche de fond `AXMenuBar` de l'app au premier plan + `AXExtrasMenuBar`
  de chaque app (timeout court), toutes les 2 s tant qu'une épingle est voulue, et à chaque changement d'app active.
- [x] **3. Vue** — `NotchRootView` : oreilles affichées seulement si elles tiennent, sinon au survol ;
  le survol reste actif tant que la souris est sur les oreilles (play/pause cliquable).
- [x] **4. Réglages** — section « Encoche » : état de l'autorisation Accessibilité + bouton pour l'accorder.
- [x] **5. Vérification** : `swift test`, build, test réel WebStorm (menu Window) et Messages.

### Review
- Tests : `swift test` → 42 verts (6 nouveaux sur `MenuBarLayout`, cotes relevées sur la machine).
- Vérifié en réel (build de dev, captures dans `.claude/screenshots/playwright/menubar-*.png`) :
  WebStorm → « Git » et « Window » redeviennent visibles ; Messages → le chevron « « » à droite de l'encoche aussi ;
  au survol de l'encoche, les épingles réapparaissent.
- Bug trouvé en vérifiant : le contenu de l'épingle (pochette, play) restait dessiné sans son fond noir → `SidePins` suit maintenant `pinActive`.
- **Limite** : signature ad-hoc → l'autorisation Accessibilité est liée au hash du binaire et sera probablement
  à redonner après chaque mise à jour Sparkle (repli : épingles au survol). Une signature Developer ID réglerait ça.

# TODO — extension « Vidéo » (téléchargeur de liens → mp4)

Décisions validées : moteur **yt-dlp**, interface = **nouvel onglet « Vidéo »** (pas de drag & drop de lien sur l'encoche).

## Plan

- [x] **1. Logique pure + tests** — `Sources/Cubby/Video/VideoLink.swift`
  - `VideoLink.parse(_:)` : extrait la 1re URL http(s) d'un texte collé (les liens de partage contiennent souvent du texte autour), rejette le reste.
  - `YTDLPOutput` : parse les lignes `[download]  42.3% of ...` et le chemin final (`--print after_move:filepath`) → progression 0…1.
  - Tests dans `Tests/CubbyTests/VideoLinkTests.swift`.
- [x] **2. Moteur** — `Sources/Cubby/Video/VideoEngine.swift`
  - Binaire yt-dlp copié du bundle (`Resources/yt-dlp`) vers `~/Library/Application Support/Cubby/bin/` au 1er usage (le bundle est signé, on n'y écrit pas).
  - Mise à jour auto : `yt-dlp -U` sur la copie Application Support, au plus 1×/jour, en tâche de fond.
  - ffmpeg : cherché dans Application Support, puis `/opt/homebrew/bin`, `/usr/local/bin`. Absent → yt-dlp bascule sur un format mp4 déjà combiné (`b[ext=mp4]/b`) ; l'UI propose alors de télécharger ffmpeg (étape 4).
  - Options : `-f "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/b" --merge-output-format mp4 --newline --no-playlist -o "~/Downloads/%(title).80B [%(id)s].%(ext)s"`.
  - `Process` async, annulable, stderr capturé pour des messages d'erreur lisibles.
- [x] **3. Modèle + onglet**
  - `VideoModel` (`@MainActor ObservableObject`) : états `idle / downloading(progress) / done(URL) / failed(message)`.
  - `Tabs/VideoTabView.swift` : champ lien (collage auto du presse-papiers à l'ouverture si c'est une URL), bouton Télécharger/Annuler, barre de progression, « Afficher dans le Finder » à la fin. Textes via `Loc` (FR/EN).
- [x] **4. Câblage** (comme le pomodoro)
  - `HubTab.video` + titres EN/FR dans `NotchShellModel.swift`.
  - `NotchRootView.swift` : flag `@AppStorage`, filtre des onglets, hauteur de l'onglet, `case .video`.
  - `MarketModel.swift` : `wiredFlags["video"]` + entrée dans `bundled`.
  - `catalog.json` : entrée `video`, `available: true`.
- [x] **5. Packaging** — `package.sh` télécharge `yt-dlp_macos` (version épinglée + SHA-256 vérifié) dans `Contents/Resources/`, `chmod +x`, signature ad-hoc incluse. Mettre à jour `THIRD-PARTY-NOTICES.md` (yt-dlp = Unlicense).
- [x] **6. Vérification** : `swift test`, `swift build`, puis téléchargement réel d'un lien public (X ou Instagram) et lecture du mp4 obtenu. Preuve : fichier présent dans `~/Downloads`, `ffprobe` OK.
- [ ] **7. Docs** : README + pages landing (FR/EN) — **après** la sortie, pas avant ; commit `docs:` séparé.

## Points d'attention

- **Release automatique** : un push sur `main` hors `docs/` publie une release + mise à jour Sparkle. Travailler sur une branche `feat/video-extension`, ne merger qu'une fois vérifié.
- **Modif non commitée existante** dans `NotchRootView.swift` (pas liée) : la committer ou la mettre de côté avant l'étape 4 pour garder des commits propres.
- **Fragilité** : les sites changent, yt-dlp se met à jour en quelques jours → d'où la mise à jour auto. Instagram/Facebook privés ou derrière login ne marcheront pas sans cookies (hors périmètre v1).
- **Usage** : pour du contenu dont l'utilisateur a le droit de garder une copie ; mention discrète dans l'UI.

## Review
- Tests : `swift test` → 18 verts (8 nouveaux sur le parsing lien/sortie yt-dlp).
- Vérifié pour de vrai : `VideoEngine` a téléchargé un mp4 H.264/AAC (ffprobe) avec progression ; un lien invalide remonte l'erreur yt-dlp lisible ; `package.sh` embarque yt-dlp (SHA-256 vérifié, `--version` OK).
- Bug trouvé en vérifiant : `--print` rend yt-dlp muet → ajout de `--no-quiet --progress`. AV1 non lisible partout → sélecteur de format H.264 d'abord.
- **Non vérifié** : l'onglet dans l'encoche (rendu, saisie clavier, copie depuis le bundle) et un lien Instagram/X/Facebook réel — à tester à la main sur `dist/Cubby.app`.
- Cookies navigateur (v1.1) : menu 👤 dans l'onglet → `--cookies-from-browser`. Identifiant revalidé contre l'enum avant d'atteindre la ligne de commande. Safari sans « Accès complet au disque » → message dédié (erreur réelle reproduite). Chrome/Brave/Edge déclenchent l'invite du trousseau : non testé de bout en bout.
- Étape 7 (README + landing) volontairement non faite : après la release.
