---
layout: default
title: Command Summary
nav_order: 5
---

<!-- markdownlint-disable MD033 MD024 -->

<div class="lang-fr" style="display:none" markdown="1">

# Résumé des commandes

Cette page résume les commandes `ArgumentParser` implémentées dans :
- `Sources/caked/Commands`
- `Sources/cakectl/Commands`

## Modèle de commandes

- `caked` est la surface de commandes du démon/hyperviseur local.
- `cakectl` est la surface de commandes du client gRPC.
- La plupart des opérations VM/image/réseau existent des deux côtés, sous des noms similaires.

## Groupes de commandes communs (`caked` et `cakectl`)

### Cycle de vie et exécution des VM

- `build` — crée une VM à partir d'une image cloud, en la téléchargeant et en la convertissant si nécessaire ; cloud-init s'exécute au premier démarrage.
- `launch` — construit et démarre une VM.
- `spawn` (alias : `create-from-disk`) — crée une VM à partir d'un disque racine **existant** (fichier image raw ou périphérique bloc physique) sans cloud-init. Voir [Créer une VM à partir d'un disque existant](#spawning-from-an-existing-disk).
- `spawn-start` — identique à `spawn`, puis démarre immédiatement la VM.
- `start` / `stop` / `restart` / `suspend` — contrôlent l'état d'exécution de la VM.
- `delete` / `duplicate` / `rename` / `configure` — gèrent le cycle de vie et la configuration de la VM.
  `duplicate`, `template create` et `push` peuvent être annulés : Ctrl-C dans `caked`/`cakectl` (ou `cakectl tasks cancel <id>`), le bouton Annuler de la fenêtre d'attente dans Caker.app (duplication et création de modèle). La VM temporaire (démarrée pour réinitialiser cloud-init d'une VM Linux) est arrêtée et supprimée, ainsi qu'un modèle en cours d'écriture ; la VM source n'est pas modifiée. Pour `push`, les références déjà envoyées restent dans le registre.
- `list` / `infos` / `waitip` — inspectent l'inventaire des VM, leurs détails et la disponibilité de l'IP.
- `exec` / `sh` — exécutent des commandes dans le contexte de la VM invitée.
- `mount` / `umount` — gèrent les montages de la VM.
- `vnc` — ouvre une fenêtre de client VNC native connectée à l'affichage d'une VM en cours d'exécution.

### Images et registres

- groupe `image` : `list`, `info`, `pull`.
- `pull` / `push` — transfèrent des images de VM.
- `login` / `logout` — authentification au registre.
- groupe `remote` : `add`, `delete`, `list`.
- groupe `template` : `create`, `delete`, `list`.
- `purge` — nettoie les caches/images selon les options de rétention/budget.

### Réseaux

- groupe `networks` : `infos`, `list`, `create`, `configure`, `delete`, `start`, `stop`.
- Le réseau `default` (anciennement `nat` / `NAT shared network`; ces anciens noms ne sont normalisés en `default` que dans les attachements réseau des VM) est un réseau partagé géré par caked, sans isolation entre VM. Il est réservé : `create`, `configure` et `delete` le refusent. Son CIDR se règle dans Réglages > Avancé (`local.default-network`, pris en compte au redémarrage suivant).
- `create`/`configure` acceptent `--dns` : le processus qui exécute le réseau démarre alors le résolveur DNS de compose sur la passerelle du réseau, voir [Compose](compose). Activé par défaut sur `default`. Dans la version à télécharger, le résolveur est le serveur DNS principal du réseau (port 53, autres noms transmis aux résolveurs de l'hôte) ; dans la version App Store il n'écoute que sur le port 28053.
- Dans la version à télécharger, un réseau partagé ou hôte exécuté par root (macOS 26+) est servi par le serveur DHCP propre à caked au lieu de celui de vmnet, avec sa propre table de baux dans `<CAKE_HOME>/net/<nom>/dhcpd_leases` ; `--dhcp-lease` est alors la durée de bail de ce réseau. `CAKED_VMNET_DHCP=vmnet` conserve le DHCP de vmnet. Voir [Compose](compose).
- `stop` refuse d'arrêter un réseau qu'au moins une VM en cours d'exécution utilise (`infos`/`list` distinguent les instances qui le référencent de celles qui l'utilisent activement).

### Compose

- groupe `compose` : `up`, `down`, `ps`, `rm`, `ls`, `init`, `library`. Gère des stacks multi-VM définies dans un fichier `compose.yml`. Voir [Compose](compose) pour la référence complète.
  - `up [-f file] [--wait-ip-timeout N] [services...]` — crée et démarre les services dans l'ordre de `depends_on`.
  - `down [-f file] [--force] [services...]` — arrête les services dans l'ordre inverse.
  - `ps [-f file] [services...]` — affiche le statut des services.
  - `rm [-f file] [--stop] [--force] [services...]` — supprime les VM de service et désenregistre le projet.
  - `ls` — liste tous les projets compose enregistrés (`cakectl` uniquement).
  - `init [-f/--force]` — écrit un modèle `compose.yml` commenté dans le répertoire courant.
  - `library [list|show|clone|sync]` — bibliothèque de modèles `compose.yml` (locale, sans passer par `caked`) ; voir [Compose](compose).

### Environnements `.cakerenv`

- `init`, `up`, `down` (commandes de premier niveau, à ne pas confondre avec `compose init/up/down`). Gèrent la ou les VM de développement décrites dans un fichier `.cakerenv` à la racine d'un projet. Voir [Environnements `.cakerenv`](cakerenv) pour le format du fichier.
  - `init [-f/--force]` — écrit un modèle `.cakerenv` commenté dans le répertoire courant.
  - `up [-f/--env-file path] [--wait-ip-timeout N] [vm...]` — crée les VM absentes et démarre les autres, dans l'ordre de `depends-on`.
  - `down [-f/--env-file path] [--force] [vm...]` — arrête les VM dans l'ordre inverse.

### Mises à jour

- `auth` — certificats clients qui authentifient les clients gRPC, signés par l'autorité de certification de `caked` (`cakectl auth` passe par le service connecté, `caked auth` agit en local). Un service en TLS avec ses propres certificats et sans phrase de passe n'accepte que son certificat client et ces certificats, tant qu'ils ne sont ni supprimés ni expirés ; supprimer un certificat refuse les nouvelles connexions faites avec lui. La révocation ne s'applique que si le `--ca-cert` du service contient exactement l'autorité de `caked` (`ca.pem` ou une copie identique, reconnue à son contenu) ; si on y ajoute une autre autorité, la vérification TLS classique s'applique (tout certificat signé par l'une d'elles est accepté, comme avant) et `auth delete` ne révoque rien. Le `--ca-cert` du client sert seulement à vérifier le serveur. Avec une phrase de passe, le certificat client n'est pas demandé. `auth create` dépose par défaut `<name>.cakerauth` dans iCloud quand il est disponible (conteneur iCloud de l'app, sinon `iCloud Drive/Caker`, ou `--icloud-dir`), chiffré par un code d'appairage affiché une seule fois (`--passphrase` pour le choisir, `--no-encryption` pour l'écrire en clair) : l'app iOS le liste, demande le code et configure le TLS mutuel (une copie est aussi conservée dans le stockage clé-valeur d'iCloud pour l'app Apple TV, même non chiffrée) ; `<name>.cakercert` (certificat, clé et CA dans un seul fichier PEM, importable dans Caker) est écrit aussi, dans `-o/--output/--dir` ou le répertoire courant. `--no-icloud`, ou l'absence d'iCloud, écrit seulement ce fichier.
  - `create [name]` — émet un certificat (sans nom : `Caker-<nom d'hôte du service>`, rendu unique par `-2`, `-3`… localement) et écrit `<name>.cakercert` (certificat, clé privée et CA dans un seul fichier PEM, mode 0600 ; `cakectl --cakercert <fichier>` s'en sert pour se connecter) dans `--output` (répertoire courant par défaut ; `ca` est un nom réservé, sans distinction de casse). `--days` fixe la validité (1 à 3650, 365 par défaut, sans dépasser celle de l'autorité), `--force` remplace les fichiers existants. La clé privée n'est pas conservée par `caked`.
  - `list` (`ls`) — liste les certificats émis (nom, empreinte, création, expiration, état).
  - `delete <name-or-fingerprint>` (`rm`) — supprime un certificat.
- `check-update` — indique si une version de Caker plus récente que celle installée est publiée, en lisant le même flux (appcast Sparkle) que « Vérifier les mises à jour… » dans Caker.app, sur le même canal (`appcast.xml` ou `appcast-prerelease.xml`). La commande ne fait qu'informer : `caked` et `cakectl` étant livrés dans Caker.app, installez la nouvelle version (ou utilisez « Vérifier les mises à jour… ») pour mettre à jour les trois. Elle s'exécute en local : `cakectl check-update` n'interroge pas le `caked` connecté, lancez `caked check-update` sur la machine d'un démon distant. `--json` renvoie `currentVersion`, `latestVersion`, `updateAvailable`, `downloadURL`, `releaseNotesURL`, `publishedAt` et `feedURL`. Absente de la version App Store, mise à jour par l'App Store.

## Commandes spécifiques à `caked`

- groupe `certificates` :
  - `get` — affiche les chemins des certificats
  - `generate` — génère des certificats TLS
  - `agent` — génère des certificats d'agent
- `convert` — convertit une image disque VMDK ou QCOW2 au format raw (pur Swift, aucun outil externe requis).
  - `--source-format` / `-f` — format source : `qcow2` (par défaut) ou `vmdk`.
- `service` — point d'entrée de gestion du service/démon.
  - `install` — installe `caked` en tant qu'agent launchctl.
  - `listen` — démarre l'écouteur du démon avec les options notables suivantes :
    - `--rest` — active le serveur API REST compatible LXD (port par défaut 8443 pour HTTPS, 8080 pour HTTP).
    - `--rest-port <port>` — modifie le port d'écoute de l'API REST.
    - `--web-ui <path>` — sert l'interface Web fournie depuis un répertoire ou une archive `.zip` sur `/ui`.
    - `--address` / `-l` — modifie l'adresse d'écoute gRPC.
    - `--disable-tls` — désactive TLS.
    - `--imds-port <port>` — port non privilégié sur lequel IMDS écoute, joignable directement par les invités sans root (par défaut `28080`). Voir [IMDS](imds).
  - `status` — rapporte le statut du démon.
  - `stop` — arrête le démon en cours d'exécution.
- `vmrun` — commande interne d'exécution de VM (masquée/interne).
- `import` — importe une VM externe (Multipass ou VMware Fusion) depuis un fichier/URL.
- `relocate <chemin>` — déplace le répertoire cake home (`CAKE_HOME` : VM, images, caches) vers un autre dossier ou volume et le mémorise pour les exécutions suivantes. Refusé tant que le démon `caked`, une VM ou un réseau est en cours d'exécution. Équivalent dans Caker.app : Réglages > Avancé > Stockage > Déplace…. **Indisponible dans la version App Store**, dont le cake home est toujours le conteneur App Group — voir [Sandbox](sandbox).
- sous-commandes internes/admin supplémentaires de `networks` :
  - `set-dhcp-lease`
  - `restart`
  - `run` (interne)
  - `imds-redirect` (interne, root requis) — installe/retire la redirection `pf` d'alias d'adresse pour `169.254.169.254`, voir [IMDS](imds).

## Commandes spécifiques à `cakectl`

- `certificate` — Gère les certificats pour authentifier l'API REST.

## Installation IPSW macOS

`build` accepte un fichier `.ipsw` comme source d'image sur les hôtes Apple Silicon. Le backend d'installation est choisi automatiquement selon le contenu de l'IPSW.

### Sélection du backend

| Version macOS invitée | Backend utilisé | Disponibilité |
| --- | --- | --- |
| macOS 26 ou antérieur | `VZMacOSInstaller` (framework système) | Tous les builds |
| macOS 27 (Golden Gate) ou plus récent | AMRestore (SPI `AppleMobileDeviceRestore`) | Tous les builds |

Le chemin AMRestore peut être forcé pour n'importe quel IPSW en définissant la clé UserDefaults `CakerForceVirtualInstallBackend` (utile pour les tests) :

```bash
defaults write com.aldunelabs.Caker CakerForceVirtualInstallBackend -bool true
```

Supprimez la surcharge une fois terminé :

```bash
defaults delete com.aldunelabs.Caker CakerForceVirtualInstallBackend
```

### Fonctionnement du chemin AMRestore

1. La VM est démarrée en **mode DFU** en utilisant la propriété privée `_forceDFU` sur `VZMacOSVirtualMachineStartOptions`.
2. Caker attend que la VM apparaisse comme un appareil AMRestore restaurable (identifié par son ECID — l'identifiant de puce unique intégré à l'identifiant machine).
3. L'IPSW est transmis à `AMRestorableDeviceRestore`, qui effectue la personnalisation auprès de `gs.apple.com` et flashe l'image. La VM s'arrête une fois l'opération terminée.

Les journaux de restauration sont écrits dans `~/Library/Application Support/Caker/VirtualInstall/Logs/` (quatre fichiers : `global.log`, `host.log`, `device.log`, `serial.log`).

### Limitations

- **Apple Silicon uniquement** — le SPI AMRestore n'existe pas sur les Mac Intel.
- Nécessite macOS 26 ou ultérieur sur l'**hôte**.

<a name="packerlite-fr"></a>
### PackerLite : provisioning automatisé (macOS et Linux)

Quand `build`/`create` est lancé avec `--autoinstall`, une fois l'installation terminée, `caked` pilote automatiquement le premier démarrage de la VM via **PackerLite** — un mini-moteur intégré inspiré de Packer (`boot_command`), sans dépendre d'aucun binaire ou plugin externe. Sans `--autoinstall`, aucun provisioning automatique n'a lieu.

Un fichier présent sur ce Mac (ISO, IPSW) se construit avec `caked build` : `cakectl` refuse les fichiers locaux. L'installation automatique se connecte en SSH avec le mot de passe, d'où `--password` et `--clear-password`.

```bash
cakectl build my-vm https://updates.cdn-apple.com/.../UniversalMac_26.6_25G72_Restore.ipsw --autoinstall --user admin --password admin --clear-password
caked build my-vm "iso://$PWD/Fedora-Workstation-Live-x86_64-42.iso" --autoinstall --user admin --password admin --clear-password
# Windows 11 : installation sans surveillance (hors PackerLite) ; le nom du fichier ISO doit contenir « windows »
caked build my-win11 iso:///chemin/Windows11_Client_arm64_en-us_26300_9457.iso --cpus 4 --memory 8192 --disk-size 64 --autoinstall --user admin --password admin --clear-password
```

> Windows 11 est installé par un installateur dédié, pas par PackerLite. **Le nom du fichier ISO doit contenir `windows`** (ou `win11`/`win10`), sinon `--autoinstall` ne fait rien. Détails dans [Provisioning & Recording](provisioning#autoinstall-fr). Variables `--var` propres à Windows : `WINDOWS_KEY` (clé de produit), `WINDOWS_FRAME_SEGMENT_MIB` (tampon d'affichage, 16 à 256 Mo) `WINDOWS_AUDIO=0` (ne pas installer le pilote son) `WINDOWS_AUTOLOGON=1` (ouvrir la session automatiquement à chaque démarrage) et `WINDOWS_WHQL_ONLY=1` (n'installer que des pilotes signés par Microsoft : ni son, ni redimensionnement de l'affichage).

| Option | Description |
| --- | --- |
| `--autoinstall` | Active le provisioning automatique (requis dans tous les cas). |
| `--template <chemin>` | Template YAML PackerLite personnalisé ; contourne la détection automatique. |
| `--macos-version <version>` | Version macOS pour choisir le template intégré si elle ne peut pas être déduite du nom de fichier IPSW. |
| `--var <clé=valeur>` | Définit une variable de template (`${var.clé}`), répétable. |

**Voir la page dédiée [Provisioning & Recording](provisioning#autoinstall-fr)** pour : la résolution complète du template (macOS et Linux), la liste des templates intégrés, le format YAML et le vocabulaire complet des tokens `boot_command`, `provision` (relancer le provisioning sur une VM déjà construite, en local ou via `cakectl`), l'enregistrement vidéo de débogage, et `caked record` (enregistrer une session manuelle pour produire un template).

<a name="conteneurs-fr"></a>
### Images de conteneur (Docker)

`build`/`launch` acceptent une image de conteneur ordinaire (`docker://nginx:alpine`, `ocis://ghcr.io/…`) : la VM démarre alors avec un noyau Linux séparé. Voir le [guide utilisateur](user-guide#fr-conteneurs).

| Option | Description |
| --- | --- |
| `--kernel <chemin-ou-url>` | Noyau Linux à utiliser ; par défaut celui de Kata Containers. |
| `--initrd <chemin-ou-url>` | Disque mémoire initial pour ce noyau. |
| `--kernel-cmdline <paramètres>` | Paramètres ajoutés à la ligne de commande du noyau. |
| `-e, --env <NOM=valeur>` | Variable d'environnement de l'image, répétable. |

<a name="alias-fr"></a>
### Sélection rapide d'image : `--alias` et `aliases`

Plutôt que de coller une URL d'image brute, `build`/`create`/`launch` acceptent un identifiant court du catalogue via `--alias` :

```bash
caked build --alias macos12 nouvelle-vm --autoinstall --user admin --password admin --clear-password
cakectl build --alias ubuntu2604 nouvelle-vm
cakectl launch --alias fedora44Server ma-vm --autoinstall --user admin --password admin --clear-password
```

`--alias` résout l'identifiant fourni contre le catalogue `VMImages.json` embarqué (le même catalogue que le sélecteur d'images de l'assistant Caker.app) et remplace l'URL/le format de disque par ce que le catalogue indique pour cet identifiant. Pour une entrée `ipsw` dont l'identifiant correspond aussi à une version macOS connue (ex. `macos12`), `--macos-version` est automatiquement renseigné si vous ne l'avez pas précisé vous-même. Chaque identifiant du catalogue est unique : CentOS, openSUSE et Alpine proposent à la fois une ISO d'installation et une image cloud préconstruite, donc leurs entrées `iso` utilisent un identifiant suffixé par `-iso` (ex. `centos10-iso`, `alpine324-iso`) pour rester accessibles à côté de l'identifiant `cloud` correspondant (`centos10`, `alpine324`).

Pour lister tous les identifiants acceptés par `--alias`, avec leur catégorie (`ipsw`/`iso`/`cloud`) :

```bash
caked aliases
cakectl aliases
```

`caked aliases` lit le catalogue local, tandis que `cakectl aliases` interroge le `caked` connecté (gRPC) : la liste affichée est donc celle contre laquelle ce `caked` résoudra `--alias`, y compris son propre `<CAKE_HOME>/VMImages.json`, même s'il tourne sur une autre machine.

Le catalogue lui-même — `<CAKE_HOME>/VMImages.json`, s'il existe, prend le pas sur la version embarquée dans l'application ; voir `VMImageCatalog.refreshFromGitHub()` pour le rafraîchir depuis le dépôt.

<a name="provision-fr"></a>
### `provision` et `record`

- **`caked provision`/`cakectl provision <vm>`** relance PackerLite sur une VM déjà construite (build sans `--autoinstall`, ou provisioning à refaire), en local ou à distance via gRPC.
- **`caked record <vm>`** enregistre une session manuelle (clics/frappes dans une fenêtre locale) et produit un template `.packerlite.yaml` prêt à l'emploi — l'inverse de `provision`.

```bash
cakectl provision my-vm
caked record my-vm --output ./mon-template.packerlite.yaml
```

**Voir la page dédiée [Provisioning & Recording](provisioning#provision-fr)** pour le détail complet : résolution de version/plateforme stockée par la VM, options, l'enregistrement vidéo de débogage automatique du provisioning, et pour `record` — pause/reprise, clics assistés par OCR (mode repérage), le repli des délais dans `timeout=`, le routage `pre_boot_command` pour Linux, et le format du fichier produit.

### `exec` et `sh` : l'utilisateur dans l'invité

`caked`/`cakectl` `exec` et `sh` s'exécutent dans l'invité **sous le compte configuré de la VM** (celui de `--user` à la construction, `admin` par défaut), **et non plus en root**. L'agent tourne en root dans l'invité Linux ; il démarre le shell ou la commande avec les uid, gid et groupes de ce compte, `HOME`, `USER`, `SHELL`, `XDG_RUNTIME_DIR` et la propriété du terminal. Pour une VM avec les [fenêtres seamless](https://github.com/Fred78290/cakeagent/wiki/seamless-windows), c'est aussi ce qui permet à un programme graphique lancé depuis ce shell de s'ouvrir sur l'hôte : le compositeur appartient à l'utilisateur, pas à root.

L'option `--user <nom>` choisit un autre compte :

```bash
cakectl exec myvm -- id                  # sous le compte configuré de la VM (pas root)
cakectl exec --user root myvm -- id      # explicitement root
cakectl sh --user bob myvm               # shell de l'utilisateur bob
cakectl exec myvm -- sudo apt update     # une commande qui exige root : sudo dans l'invité
```

- Pour obtenir root, passez `--user root` ou utilisez `sudo` dans l'invité : un script qui supposait root par défaut doit être adapté.
- Si le compte n'existe pas dans l'invité, la commande échoue avec un message explicite au lieu de retomber sur root.
- Un utilisateur autre que celui de la VM obtient, pour une VM seamless, son propre compositeur de fenêtres à la demande (ses fenêtres portent le préfixe `<utilisateur> :`).
- Cela demande un cakeagent récent dans l'invité Linux (v1.0.310 ou plus). Les invités macOS (agent Swift) et Windows ignorent `--user` et gardent le compte de l'agent ; un agent ancien aussi.

### `app` : démarrer les applications d'une VM Linux

`cakectl app` (et `caked app list|run|create-launcher` en local) liste et démarre les applications (fichiers `.desktop`) d'une VM Linux démarrée, par le cakeagent de l'invité. Leurs fenêtres s'affichent sur le bureau du Mac quand la VM a les fenêtres intégrées activées (`--seamless`, voir [Fenêtres intégrées](seamless-windows)).

```bash
cakectl app list myvm                                # identifiant, nom et description de chaque application
cakectl app run myvm firefox                         # identifiant (org.mozilla.firefox), nom ou dernier mot de l'identifiant
cakectl app run myvm --command -- foot -e htop       # un programme de l'invité, avec ses arguments
cakectl app create-launcher myvm firefox             # crée ~/Applications/Firefox (myvm).app
```

- `app run` affiche les fenêtres tant que la VM tourne, sauf si un autre processus (Caker.app, `cakectl sh`/`exec`/`seamless`) le fait déjà : l'application est alors simplement démarrée. `--start` démarre la VM si elle est arrêtée et `--wait <secondes>` attend que l'agent réponde.
- Un nom qui correspond à plusieurs applications est refusé, avec la liste des candidates : donnez l'identifiant complet.
- `create-launcher` crée une petite application macOS (Dock, Spotlight, Launchpad) qui exécute `cakectl app run` (ou `caked app run` pour `caked app create-launcher`) ; son icône est celle de l'application dans l'invité, si elle en a une. Les options de connexion (`--connect`, `--disable-tls`, `--system`) y sont conservées, jamais le mot de passe.
- Les applications en terminal (`Terminal=true` : `htop`, `vim`) sont lancées dans l'émulateur de terminal de l'invité (`foot -e htop`) ; sans émulateur, l'application est démarrée telle quelle.
- L'icône du lanceur est cherchée dans les thèmes d'icônes de l'invité (système, snap, Flatpak) : un PNG d'au moins 128 points, sinon le SVG ; une application sans icône donne l'icône générique.
- `caked app run` accepte aussi `--start` et `--wait` ; le lanceur de `caked app create-launcher` exécute `caked` lui-même (sans service), celui de `cakectl` exécute `cakectl`.
- Dans Caker.app, le bouton « Applications » de la barre d'outils de la fenêtre d'une VM Linux (fenêtres intégrées, agent actif) ouvre la liste avec l'icône de chaque application ; un bouton, à droite de la ligne survolée, crée un lanceur (pour une VM du service local, ou exécutée par l'application ; pas pour un service distant).
- Les applications se démarrent sans argument ni fichier. Cela demande le cakeagent livré avec cette version (`seamless apps`/`launch`).

### `agent` : afficher, installer et mettre à jour le cakeagent d'une VM

`caked agent` et `cakectl agent` gèrent le cakeagent d'une VM démarrée depuis la ligne de commande, sans passer par le bouton « Install agent » / « Update agent » de Caker.app. `caked` agit sur les VM de cet hôte, `cakectl` sur celles du `caked` auquel il se connecte (mêmes appels `Info` et `InstallAgent` que l'application).

```bash
cakectl agent version myvm      # version de l'agent dans l'invité, comparée à celle que cette version installe
cakectl agent install myvm      # installe toujours l'agent (via SSH), même s'il est déjà là
cakectl agent update myvm       # n'installe que si la version de l'invité diffère
cakectl agent update --force myvm
caked agent update myvm --ssh-timeout 60
```

- La VM doit être démarrée : `install` et `update` passent par SSH, `version` interroge l'agent lui-même. Pour une VM arrêtée, `version` le dit au lieu d'échouer.
- `version` affiche `agent <version> is up to date`, ou la version installée à côté de celle de cette version quand `update` est nécessaire ; avec `--json`, la sortie contient `version`, `expected` et `upToDate`. Une version vide veut dire que l'agent n'est pas installé ou ne répond pas.
- `install` et `update` terminent avec un code de sortie non nul si l'installation échoue (VM arrêtée, SSH injoignable…). `update` ne fait rien et réussit quand l'agent est déjà à la bonne version ; `--force` réinstalle quand même.
- `--ssh-timeout <secondes>` (30 par défaut) est le temps pendant lequel l'hôte attend le serveur SSH de l'invité. Pour `cakectl`, `--timeout` reste le délai de connexion à `caked`.
- L'installation redémarre le service de l'agent dans l'invité : attendez quelques secondes avant d'interroger `version` de nouveau.

## Notes

- Certaines commandes sont internes ou masquées dans la sortie d'aide de `caked` (`vmrun`, certaines sous-commandes `networks`).
- Les options/indicateurs exacts sont définis dans les types `*Options` et fichiers de commande correspondants.
- Si le service `caked` est déjà actif, n'exécutez pas les commandes `caked` directement ; utilisez `cakectl` pour interagir avec le service en cours d'exécution.

## Exemples

### Opérations de base sur les VM
```bash
# Créer et démarrer une VM
cakectl launch myvm --image ubuntu:22.04

# Lister les VM en cours d'exécution
cakectl list

# Exécuter une commande dans la VM
cakectl exec myvm -- ls -la

# Arrêter la VM
cakectl stop myvm
```

### Gestion des images
```bash
# Récupérer une image
cakectl pull ubuntu:22.04

# Lister les images locales
cakectl image list

# Pousser une image personnalisée
cakectl push myregistry.com/myimage:latest
```

<a name="disk-formats-raw-and-asif-fr"></a>
## Formats de disque : raw et ASIF

Caker prend en charge deux formats d'image de disque racine, sélectionnés avec `--disk-format` / `-f` sur `build` et `launch` :

| Format | Valeur | Exigence hôte | Description |
| --- | --- | --- | --- |
| Raw | `raw` | Tout macOS supporté | Image disque plate redimensionnée en étendant le fichier. Par défaut sur les hôtes antérieurs à macOS 26. |
| ASIF | `asif` | macOS 26 (Tahoe) ou ultérieur | Apple Sparse Image Format, créé et géré avec `diskutil image`. Efficace en espace — le fichier n'occupe que les blocs réellement écrits par l'invité. **Par défaut sur macOS 26+.** |

```bash
# Créer une VM avec un disque racine ASIF (macOS 26+, par défaut là-bas)
cakectl build myvm --disk-size 40 --disk-format asif ubuntu:noble

# Forcer le format raw
cakectl build myvm --disk-size 40 --disk-format raw ubuntu:noble
```

Notes :

- ASIF nécessite macOS 26 ou ultérieur sur l'**hôte**. Sur les hôtes plus anciens, le format n'est pas disponible et `raw` est utilisé.
- Caker reconnaît un disque ASIF grâce à son extension `.asif` **ou** à son en-tête magique `shdw` ; une image ASIF existante est donc détectée quel que soit son nom de fichier.
- L'agrandissement d'un disque avec `configure --disk-size <GiB>` utilise `diskutil image resize` pour les disques ASIF et la troncature de fichier pour les disques raw. La VM doit d'abord être arrêtée. La réduction n'est pas prise en charge.

### ⚠️ Le redimensionnement de disque ASIF n'est pas disponible en ligne de commande dans la version App Store (sandboxée)

La version App Store de Caker s'exécute dans le App Sandbox de macOS, ce qui empêche l'interface en ligne de commande `caked`/`cakectl` et le service en arrière-plan d'invoquer `diskutil image resize`. Toute tentative de redimensionner un disque ASIF depuis la CLI échoue avec :

```text
Resize disk is not available in sandboxed mode with command line interface, ...
```

Pour redimensionner un disque ASIF dans la version sandboxée, vous pouvez soit :

1. **Utiliser l'application Caker** — le redimensionnement depuis l'interface des paramètres de la VM fonctionne normalement, ou
2. **Exécuter la commande `diskutil` manuellement** dans Terminal (avec la VM arrêtée) :

```bash
diskutil image resize --size=<new-size>G "$(caked home)/vms/<vm-name>.cakedvm/disk.img"
```

Lorsque le redimensionnement est refusé, l'application Caker affiche la commande exacte à exécuter pour votre VM. Les disques raw et le build en téléchargement direct ne sont pas concernés — `configure --disk-size` y fonctionne normalement.

## Créer une VM à partir d'un disque existant

`spawn` et `spawn-start` enregistrent une nouvelle VM qui démarre directement depuis un disque **existant** — un fichier image raw que vous possédez déjà, ou un périphérique bloc physique (`/dev/diskN`). Aucune image n'est téléchargée ou convertie, et cloud-init ne s'exécute pas par défaut.

### Quand utiliser `spawn` plutôt que `build`

| | `build` / `launch` | `spawn` / `spawn-start` |
| --- | --- | --- |
| Disque racine | Téléchargé / converti depuis une URL | Fourni par vous (image ou périphérique bloc) |
| cloud-init | S'exécute au premier démarrage | Désactivé par défaut ; activable avec `--use-cloud-init` |
| Usage typique | VM Linux/macOS fraîches à partir d'images cloud | Images préconfigurées, disques physiques, VM migrées |

### Syntaxe

```text
caked spawn [options] <name> <root-disk>
caked spawn-start [options] <name> <root-disk>
```

`<root-disk>` peut être :

- Un chemin absolu ou avec expansion `~` vers une image disque raw (`/path/to/disk.img`)
- Un périphérique bloc physique (`/dev/disk4`) — nécessite macOS 14 ou ultérieur

### Options

| Option | Défaut | Description |
| --- | --- | --- |
| `-c, --cpus <num>` | `1` | Nombre de vCPU |
| `-m, --memory <MB>` | `512` | RAM en mégaoctets |
| `--os <linux\|darwin>` | `linux` | Type d'OS invité |
| `--disk <path>` | — | Disque supplémentaire attaché (répétable) |
| `-u, --user <name>` | `admin` | Nom d'utilisateur utilisé par caked pour se connecter à l'invité (exec/sh) |
| `-w, --password <pass>` | — | Mot de passe pour l'utilisateur invité |
| `--nvram <path>` | — | Fichier NVRAM / stockage auxiliaire existant à copier (requis pour macOS sur Apple Silicon lorsqu'il n'est pas récupéré automatiquement) |
| `-a, --autostart` | désactivé | Démarrer la VM automatiquement au démarrage |
| `-t, --nested` | désactivé | Activer la virtualisation imbriquée |
| `--suspendable` | désactivé | Optimiser pour la suspension de VM (invités macOS) |
| `-p, --publish <spec>` | — | Redirection de port, syntaxe docker (répétable) |
| `-v, --mount <spec>` | — | Partage de répertoire Virtio-FS (répétable) |
| `-n, --network <spec>` | — | Interface réseau (répétable) |
| `--bridged` | désactivé | Ajouter une interface réseau en pont |
| `--net.ifnames <bool>` | `true` | Utiliser des noms d'interface prévisibles (eth0 → enp…) |
| `--display <WxH>` | `1024x768` | Résolution d'écran de l'invité |
| `--socket <url>` | — | Socket Virtio (répétable) |
| `--console <url>` | — | URL de la console série |
| `--use-cloud-init` | désactivé | Exécuter cloud-init au premier démarrage (Linux uniquement) |

`spawn-start` accepte aussi `--wait-ip-timeout <seconds>` (défaut `180`).

#### Comportement NVRAM

| Plateforme | `--nvram` fourni | `--nvram` omis |
| --- | --- | --- |
| Linux (toute architecture) | ignoré — un nouvel espace de variables EFI est toujours créé | nouvel espace de variables EFI créé |
| macOS (Apple Silicon) | le fichier fourni est copié comme stockage auxiliaire de la VM | le modèle matériel est récupéré depuis les métadonnées Apple ; un nouveau stockage auxiliaire est créé automatiquement |

#### cloud-init avec `--use-cloud-init`

Lorsque `--use-cloud-init` est passé (Linux uniquement), les options supplémentaires suivantes deviennent pertinentes :

| Option | Description |
| --- | --- |
| `-i, --ssh-authorized-key <path>` | Fichier de clé SSH autorisée à injecter |
| `-g, --main-group <name>` | Groupe principal de l'utilisateur (défaut `adm`) |
| `-o, --other-group <name>` | Groupes supplémentaires (défaut `sudo`, répétable) |
| `-k, --clear-password` | Autoriser la connexion SSH par mot de passe |
| `--cloud-init <path\|url\|->`| Fichier user-data personnalisé ou URL (`-` pour stdin) |
| `--network-config <path>` | Fichier network-config cloud-init personnalisé |

Sans `--use-cloud-init`, aucune de ces options n'a d'effet — elles sont acceptées mais ignorées.

### Exemples de spawn

```bash
# Enregistrer une VM à partir d'une image raw, 2 vCPU, 2 Gio de RAM
caked spawn myvm ~/images/ubuntu-24.04.raw -c 2 -m 2048

# Enregistrer et démarrer immédiatement, avec réseau NAT et redirection de port
caked spawn-start myvm ~/images/ubuntu-24.04.raw \
  -c 4 -m 4096 \
  --network nat \
  -p 2222:22/tcp

# Démarrer depuis un disque physique, en spécifiant les identifiants invités pour exec/sh
caked spawn diskvm /dev/disk4 --os linux -c 2 -m 4096 -u ubuntu -w secret

# Invité macOS à partir d'un disque existant — copier son NVRAM (Apple Silicon)
caked spawn macosvm ~/vms/macos.img --os darwin -c 4 -m 8192 \
  --nvram ~/vms/macos.nvram

# Invité macOS — laisser caked récupérer le modèle matériel et créer le NVRAM automatiquement
caked spawn macosvm ~/vms/macos.img --os darwin -c 4 -m 8192

# Spawn avec cloud-init activé et une clé SSH personnalisée
caked spawn webvm ~/images/ubuntu-24.04.raw \
  -c 2 -m 2048 -u ubuntu -w secret \
  --use-cloud-init -i ~/.ssh/id_ed25519.pub
```

### Périphérique bloc physique (`/dev/diskN`)

Lorsque `<root-disk>` pointe vers un périphérique bloc plutôt qu'un fichier image, caked :

1. Vérifie si des volumes du disque sont actuellement montés.
2. S'ils sont montés, propose de les démonter automatiquement (GUI) ou abandonne avec un message d'erreur (mode démon/headless) — vous devez alors exécuter manuellement `diskutil unmountDisk /dev/diskN`.
3. Ouvre le périphérique avec un **verrou exclusif** (`O_EXLOCK`) en mode lecture-écriture.
4. Transmet le descripteur de fichier ouvert au `Virtualization.framework` d'Apple en tant que `VZDiskBlockDeviceStorageDeviceAttachment`.

Le verrou est maintenu pendant toute la durée de vie de la VM, empêchant macOS de remonter le disque tant que la VM est en cours d'exécution.

> **Remarque :** L'attachement de périphériques bloc physiques nécessite macOS 14 (Sonoma) ou ultérieur et n'est **pas pris en charge dans la version App Store**. L'App Sandbox ne peut pas acquérir le verrou exclusif (`O_EXLOCK`) requis pour ouvrir un périphérique bloc en toute sécurité. Utilisez le build en téléchargement direct si vous avez besoin d'un accès disque raw.

### Prendre possession d'un périphérique physique

Les périphériques bloc macOS (`/dev/diskN`) appartiennent à `root:operator` avec le mode `0660`. Les utilisateurs ordinaires ne peuvent pas les ouvrir en lecture-écriture sans privilèges supplémentaires.

Si caked signale une erreur de **permission refusée** pour un périphérique bloc, vous avez deux options :

#### Option A — rejoindre le groupe `operator` (persistant, recommandé)

```bash
sudo dseditgroup -o edit -a "$USER" -t user operator
```

Déconnectez-vous et reconnectez-vous (ou démarrez une nouvelle session shell) pour que l'appartenance au groupe prenne effet. Ensuite, chaque périphérique `/dev/diskN` vous est accessible sans `sudo`, et vous n'avez plus jamais besoin de répéter cette étape.

#### Option B — changer le propriétaire du périphérique (par session, réinitialisé au redémarrage)

```bash
sudo chown "$USER" /dev/disk4
```

Cela modifie la propriété du nœud spécifique pour votre utilisateur. Le changement n'est **pas persistant** — macOS réinitialise la propriété des périphériques au redémarrage ou lors de la reconnexion du disque.

#### Quelle option choisir

| | Option A (groupe operator) | Option B (chown) |
| --- | --- | --- |
| Persistant | Oui | Non (réinitialisé au redémarrage / à la reconnexion) |
| Portée | Tous les périphériques bloc | Un périphérique à la fois |
| Effort | Une fois par compte utilisateur | À chaque reconnexion du disque |
| Recommandé | Oui | Tests ponctuels rapides |

Après avoir accordé l'accès avec l'une ou l'autre option, relancez la commande `spawn` ou `spawn-start` — aucun autre changement n'est nécessaire.

</div>

<div class="lang-en" style="display:block" markdown="1">

# Command Summary

This page summarizes the `ArgumentParser` commands implemented in:
- `Sources/caked/Commands`
- `Sources/cakectl/Commands`

## Command model

- `caked` is the local daemon/hypervisor command surface.
- `cakectl` is the gRPC client command surface.
- Most VM/image/network operations exist on both sides with similar names.

## Common command groups (`caked` and `cakectl`)

### VM lifecycle and execution

- `build` — create a VM from a cloud image, downloading and converting it as needed; cloud-init runs on first boot.
- `launch` — build and start a VM.
- `spawn` (alias: `create-from-disk`) — create a VM from an **existing** root disk (raw image file or physical block device) without cloud-init. See [Spawning from an existing disk](#spawning-from-an-existing-disk).
- `spawn-start` — same as `spawn`, then immediately start the VM.
- `start` / `stop` / `restart` / `suspend` — control VM runtime state.
- `delete` / `duplicate` / `rename` / `configure` — manage VM lifecycle and configuration.
  `duplicate`, `template create` and `push` can be cancelled: Ctrl-C in `caked`/`cakectl` (or `cakectl tasks cancel <id>`), the Cancel button of the wait window in Caker.app (duplicate and template creation). The temporary VM (booted to reset a Linux VM's cloud-init) is killed and deleted, and so is a template being written; the source VM is left untouched. For `push`, references already uploaded stay in the registry.
- `list` / `infos` / `waitip` — inspect VM inventory, details, and IP readiness.
- `exec` / `sh` — execute commands in guest VM context.
- `mount` / `umount` — manage VM mounts.
- `vnc` — open a native VNC client window connected to a running VM's display.

### Images and registries

- `image` group: `list`, `info`, `pull`.
- `pull` / `push` — transfer VM images.
- `login` / `logout` — registry authentication.
- `remote` group: `add`, `delete`, `list`.
- `template` group: `create`, `delete`, `list`.
- `purge` — cleanup caches/images according to retention/budget options.

### Networks

- `networks` group: `infos`, `list`, `create`, `configure`, `delete`, `start`, `stop`.
- The `default` network (formerly `nat` / `NAT shared network`; the old names are only normalized to `default` in a VM's network attachments) is a caked-managed shared network without isolation between VMs. It is reserved: `create`, `configure` and `delete` reject it. Its CIDR is set in Settings > Advanced (`local.default-network`, applied at the next restart).
- `create`/`configure` accept `--dns`: the process running the network then starts the compose DNS resolver on the network's gateway, see [Compose](compose). On by default for `default`. In the direct-download build the resolver is the network's main DNS server (port 53, other names forwarded to the host's resolvers); in the App Store build it listens on port 28053 only.
- In the direct-download build, a shared or host network run by root (macOS 26+) is served by caked's own DHCP server instead of vmnet's, with its own lease table in `<CAKE_HOME>/net/<name>/dhcpd_leases`; `--dhcp-lease` is then that network's lease time. `CAKED_VMNET_DHCP=vmnet` keeps vmnet's DHCP. See [Compose](compose).
- `stop` refuses to stop a network that at least one running VM is using (`infos`/`list` distinguish instances that reference it from instances that actively use it).

### Compose

- `compose` group: `up`, `down`, `ps`, `rm`, `ls`, `init`, `library`. Manage multi-VM stacks defined in a `compose.yml` file. See [Compose](compose) for full reference.
  - `up [-f file] [--wait-ip-timeout N] [services...]` — create and start services in `depends_on` order.
  - `down [-f file] [--force] [services...]` — stop services in reverse order.
  - `ps [-f file] [services...]` — show service status.
  - `rm [-f file] [--stop] [--force] [services...]` — remove service VMs and unregister the project.
  - `ls` — list all registered compose projects (`cakectl` only).
  - `init [-f/--force]` — write a commented `compose.yml` template in the current directory.
  - `library [list|show|clone|sync]` — library of `compose.yml` templates (local, does not go through `caked`); see [Compose](compose).

### `.cakerenv` environments

- `init`, `up`, `down` (top-level commands, not to be confused with `compose init/up/down`). Manage the development VM(s) described by a `.cakerenv` file at a project's root. See [`.cakerenv` environments](cakerenv) for the file format.
  - `init [-f/--force]` — write a commented `.cakerenv` template in the current directory.
  - `up [-f/--env-file path] [--wait-ip-timeout N] [vm...]` — create missing VMs and start the others, in `depends-on` order.
  - `down [-f/--env-file path] [--force] [vm...]` — stop VMs in reverse order.

### Updates

- `auth` — client certificates that authenticate gRPC clients, signed by `caked`'s CA (`cakectl auth` goes through the connected service, `caked auth` works locally). A service listening with TLS, its own certificates and no pass phrase accepts only its own client certificate and these certificates, as long as they are neither deleted nor expired; deleting a certificate refuses new connections made with it. Revocation applies only when the service's `--ca-cert` holds exactly `caked`'s CA (`ca.pem` or a byte-identical copy, recognized by its content); if another CA is added to it, normal CA verification applies (a certificate signed by any of them is accepted, as before) and `auth delete` revokes nothing. The client's `--ca-cert` only verifies the server. With a pass phrase, no client certificate is requested. `auth create` puts `<name>.cakerauth` in iCloud by default when it is available (the app's iCloud container, else `iCloud Drive/Caker`, or `--icloud-dir`), encrypted with a pairing code printed once (`--passphrase` to choose it, `--no-encryption` to write it in clear): the iOS app lists it, asks for the code and sets up mutual TLS (a copy is also kept in iCloud key-value storage for the Apple TV app, unencrypted ones included); `<name>.cakercert` (certificate, key and CA in one PEM file, importable in Caker) is written too, in `-o/--output/--dir` or the current directory. `--no-icloud`, or no iCloud, writes only that file.
  - `create [name]` — issue a certificate (without a name: `Caker-<service host name>`, made unique with `-2`, `-3`… locally) and write `<name>.cakercert` (certificate, private key and CA in one PEM file, mode 0600; `cakectl --cakercert <file>` connects with it) into `--output` (current directory by default; `ca` is a reserved name, case-insensitively). `--days` sets the validity (1 to 3650, 365 by default, never past the CA's own), `--force` replaces existing files. `caked` doesn't keep the private key.
  - `list` (`ls`) — list the issued certificates (name, fingerprint, creation, expiry, status).
  - `delete <name-or-fingerprint>` (`rm`) — delete a certificate.
- `check-update` — tell whether a Caker release newer than the installed one is published, by reading the same feed (Sparkle appcast) as Caker.app's "Check for Updates…", on the same channel (`appcast.xml` or `appcast-prerelease.xml`). It only reports: `caked` and `cakectl` ship inside Caker.app, so install the new release (or use "Check for Updates…") to update all three. It runs locally: `cakectl check-update` doesn't ask the connected `caked`, so run `caked check-update` on a remote daemon's host. `--json` returns `currentVersion`, `latestVersion`, `updateAvailable`, `downloadURL`, `releaseNotesURL`, `publishedAt` and `feedURL`. Not available in the App Store build, which the App Store updates.

## `caked`-specific commands

- `certificates` group:
  - `get` — show certificate paths
  - `generate` — generate TLS certs
  - `agent` — generate agent certs
- `convert` — convert a VMDK or QCOW2 disk image to raw format (pure Swift, no external tools required).
  - `--source-format` / `-f` — source format: `qcow2` (default) or `vmdk`.
- `service` — service/daemon management entry point.
  - `install` — install `caked` as a launchctl agent.
  - `listen` — start the daemon listener with the following notable flags:
    - `--rest` — enable the LXD-compatible REST API server (default port 8443 for HTTPS, 8080 for HTTP).
    - `--rest-port <port>` — override the REST API listen port.
    - `--web-ui <path>` — serve the bundled web UI from a directory or `.zip` archive at `/ui`.
    - `--address` / `-l` — override the gRPC listen address.
    - `--disable-tls` — disable TLS.
    - `--imds-port <port>` — unprivileged port IMDS listens on, directly reachable by guests with no root needed (default `28080`). See [IMDS](imds).
  - `status` — report daemon status.
  - `stop` — stop the running daemon.
- `vmrun` — internal VM runtime command (hidden/internal).
- `import` — import external VM (Multipass or VMware Fusion) from file/URL.
- `relocate <path>` — move the cake home directory (`CAKE_HOME`: VMs, images, caches) to another folder or volume and remember it for later runs. Refused while the `caked` daemon, a VM or a network is running. Caker.app equivalent: Settings > Advanced > Storage > Relocate…. **Not available in the App Store build**, whose cake home is always its App Group container — see [Sandbox](sandbox).
- `networks` extra internal/admin subcommands:
  - `set-dhcp-lease`
  - `restart`
  - `run` (internal)
  - `imds-redirect` (internal, requires root) — installs/removes the `pf` address-alias redirect for `169.254.169.254`, see [IMDS](imds).

## `cakectl`-specific commands

- `certificate` — Manage certificate to authenticate API rest.

## macOS IPSW installation

`build` accepts an `.ipsw` file as the image source on Apple Silicon hosts. The installer back-end is chosen automatically based on the IPSW content.

### Back-end selection

| Guest macOS version | Back-end used | Availability |
| --- | --- | --- |
| macOS 26 or older | `VZMacOSInstaller` (system framework) | All builds |
| macOS 27 (Golden Gate) or newer | AMRestore (`AppleMobileDeviceRestore` SPI) | All builds |

The AMRestore path can be force-enabled for any IPSW by setting the `CakerForceVirtualInstallBackend` UserDefaults key (useful for testing):

```bash
defaults write com.aldunelabs.Caker CakerForceVirtualInstallBackend -bool true
```

Remove the override when you are done:

```bash
defaults delete com.aldunelabs.Caker CakerForceVirtualInstallBackend
```

### How the AMRestore path works

1. The VM is booted in **DFU mode** using the private `_forceDFU` property on `VZMacOSVirtualMachineStartOptions`.
2. Caker waits for the VM to appear as a restorable AMRestore device (matched by its ECID — the unique chip identifier embedded in the machine identifier).
3. The IPSW is handed to `AMRestorableDeviceRestore` which performs personalization against `gs.apple.com` and flashes the image. The VM shuts down on completion.

Restore logs are written to `~/Library/Application Support/Caker/VirtualInstall/Logs/` (four files: `global.log`, `host.log`, `device.log`, `serial.log`).

### Limitations

- **Apple Silicon only** — AMRestore SPI does not exist on Intel Macs.
- Requires macOS 26 or later on the **host**.

<a name="packerlite"></a>
### PackerLite: unattended provisioning (macOS and Linux)

When `build`/`create` runs with `--autoinstall`, once installation finishes, `caked` automatically drives the VM's first boot via **PackerLite** — a small built-in engine inspired by Packer's `boot_command`, with no external binary or plugin required. Without `--autoinstall`, no automatic provisioning happens.

A file on this Mac (ISO, IPSW) is built with `caked build`: `cakectl` refuses local files. The unattended install logs in over SSH with the password, hence `--password` and `--clear-password`.

```bash
cakectl build my-vm https://updates.cdn-apple.com/.../UniversalMac_26.6_25G72_Restore.ipsw --autoinstall --user admin --password admin --clear-password
caked build my-vm "iso://$PWD/Fedora-Workstation-Live-x86_64-42.iso" --autoinstall --user admin --password admin --clear-password
# Windows 11: unattended install (outside PackerLite); the ISO file name must contain "windows"
caked build my-win11 iso:///path/Windows11_Client_arm64_en-us_26300_9457.iso --cpus 4 --memory 8192 --disk-size 64 --autoinstall --user admin --password admin --clear-password
```

> Windows 11 is installed by a dedicated installer, not by PackerLite. **The ISO file name must contain `windows`** (or `win11`/`win10`), otherwise `--autoinstall` does nothing. Details in [Provisioning & Recording](provisioning#autoinstall). Windows-specific `--var`s: `WINDOWS_KEY` (product key), `WINDOWS_FRAME_SEGMENT_MIB` (display buffer, 16 to 256 MB) `WINDOWS_AUDIO=0` (leave the sound driver out) `WINDOWS_AUTOLOGON=1` (log on automatically at every start) and `WINDOWS_WHQL_ONLY=1` (install only drivers signed by Microsoft: no sound, no display resizing).

| Option | Description |
| --- | --- |
| `--autoinstall` | Enables automatic provisioning (required in all cases). |
| `--template <path>` | Custom PackerLite YAML template; bypasses auto-detection. |
| `--macos-version <version>` | macOS version to pick the built-in template when it can't be inferred from the IPSW filename. |
| `--var <key=value>` | Sets a template variable (`${var.key}`), repeatable. |

**See the dedicated [Provisioning & Recording](provisioning#autoinstall)** page for: full template resolution (macOS and Linux), the list of built-in templates, the YAML format and complete `boot_command` token vocabulary, `provision` (re-running provisioning against an already-built VM, locally or via `cakectl`), the debug video recording, and `caked record` (recording a manual session to produce a template).

<a name="containers"></a>
### Container (Docker) images

`build`/`launch` accept an ordinary container image (`docker://nginx:alpine`, `ocis://ghcr.io/…`): the VM then boots a separate Linux kernel. See the [user guide](user-guide#en-containers).

| Option | Description |
| --- | --- |
| `--kernel <path-or-url>` | Linux kernel to use; the Kata Containers one by default. |
| `--initrd <path-or-url>` | Initial ramdisk for that kernel. |
| `--kernel-cmdline <parameters>` | Parameters added to the kernel command line. |
| `-e, --env <NAME=value>` | Environment variable of the image, repeatable. |

<a name="alias"></a>
### Quick image selection: `--alias` and `aliases`

Instead of pasting a raw image URL, `build`/`create`/`launch` accept a short catalog id via `--alias`:

```bash
caked build --alias macos12 new-vm --autoinstall --user admin --password admin --clear-password
cakectl build --alias ubuntu2604 new-vm
cakectl launch --alias fedora44Server my-vm --autoinstall --user admin --password admin --clear-password
```

`--alias` resolves the given id against the bundled `VMImages.json` catalog (the same catalog behind Caker.app's image picker) and substitutes the URL/disk format the catalog specifies for that id. For an `ipsw` entry whose id also matches a known macOS version (e.g. `macos12`), `--macos-version` is auto-populated if you didn't pass it yourself. Every id in the catalog is unique: CentOS, openSUSE, and Alpine ship both an installer ISO and a prebuilt cloud image, so their `iso` entries use an `-iso`-suffixed id (e.g. `centos10-iso`, `alpine324-iso`) to stay reachable alongside the bare `cloud` id (`centos10`, `alpine324`).

To list every id `--alias` accepts, tagged with its category (`ipsw`/`iso`/`cloud`):

```bash
caked aliases
cakectl aliases
```

`caked aliases` reads the local catalog, while `cakectl aliases` asks the connected `caked` over gRPC, so it lists the ids that `caked` will actually resolve `--alias` against, including its own `<CAKE_HOME>/VMImages.json`, even when it runs on another host.

The catalog itself — `<CAKE_HOME>/VMImages.json`, if present, overrides the version bundled with the app; see `VMImageCatalog.refreshFromGitHub()` to refresh it from the repo.

<a name="provision"></a>
### `provision` and `record`

- **`caked provision`/`cakectl provision <vm>`** re-runs PackerLite against an already-built VM (a build that skipped `--autoinstall`, or provisioning that needs redoing), locally or remotely over gRPC.
- **`caked record <vm>`** records a manual session (clicks/keystrokes in a local window) and produces a ready-to-use `.packerlite.yaml` template — the reverse of `provision`.

```bash
cakectl provision my-vm
caked record my-vm --output ./my-template.packerlite.yaml
```

**See the dedicated [Provisioning & Recording](provisioning#provision)** page for the full detail: resolving the VM's stored version/platform, options, the automatic provisioning debug video recording, and for `record` — pause/resume, OCR-assisted clicks (locate mode), folding wait gaps into `timeout=`, `pre_boot_command` routing for Linux, and the format of the produced file.

### `exec` and `sh`: the user inside the guest

`caked`/`cakectl` `exec` and `sh` run in the guest **as the VM's configured account** (the one from `--user` at build time, `admin` by default), **not as root any more**. The agent runs as root in a Linux guest; it starts the shell or command with that account's uid, gid and groups, `HOME`, `USER`, `SHELL`, `XDG_RUNTIME_DIR` and ownership of the terminal. For a VM with [seamless windows](https://github.com/Fred78290/cakeagent/wiki/seamless-windows) that is also what lets a graphical program started from that shell open on the host: the compositor belongs to the user, not to root.

`--user <name>` picks another account:

```bash
cakectl exec myvm -- id                  # as the VM's configured account (not root)
cakectl exec --user root myvm -- id      # explicitly root
cakectl sh --user bob myvm               # bob's shell
cakectl exec myvm -- sudo apt update     # a command that needs root: sudo inside the guest
```

- To get root pass `--user root` or use `sudo` in the guest: a script that assumed root by default needs adapting.
- If the account does not exist in the guest the command fails with an explicit message instead of falling back to root.
- For a seamless VM, a user other than the VM's own gets a window compositor of their own on demand (their windows are titled `<user>: `).
- This needs a recent cakeagent in the Linux guest (v1.0.310 or later). macOS guests (the Swift agent) and Windows guests ignore `--user` and keep the agent's own account, and so does an older agent.

### `app`: starting the applications of a Linux VM

`cakectl app` (and `caked app list|run|create-launcher` locally) lists and starts the applications (`.desktop` files) of a running Linux VM through the guest's cakeagent. Their windows show on the Mac's desktop when the VM has seamless windows enabled (`--seamless`, see [Seamless windows](seamless-windows)).

```bash
cakectl app list myvm                                # id, name and description of each application
cakectl app run myvm firefox                         # desktop ID (org.mozilla.firefox), name or last word of the ID
cakectl app run myvm --command -- foot -e htop       # a program of the guest, with its arguments
cakectl app create-launcher myvm firefox             # creates ~/Applications/Firefox (myvm).app
```

- `app run` shows the windows for as long as the VM runs, unless another process (Caker.app, `cakectl sh`/`exec`/`seamless`) already does: the application is then just started. `--start` starts the VM if it is stopped and `--wait <seconds>` waits for the agent to answer.
- A name that matches several applications is refused, with the candidates listed: give the full ID.
- `create-launcher` creates a small macOS application (Dock, Spotlight, Launchpad) that runs `cakectl app run` (`caked app run` for `caked app create-launcher`); its icon is the application's icon in the guest, when it has one. Connection options (`--connect`, `--disable-tls`, `--system`) are kept in it, never the password.
- Terminal applications (`Terminal=true`: `htop`, `vim`) are started in the guest's terminal emulator (`foot -e htop`); with no emulator the application is started as it is.
- The launcher's icon is looked up in the guest's icon themes (system, snap, Flatpak): a PNG of at least 128 points, else the SVG; an application with no icon gets the generic one.
- `caked app run` also takes `--start` and `--wait`; the launcher of `caked app create-launcher` runs `caked` itself (no service needed), the one of `cakectl` runs `cakectl`.
- In Caker.app, the "Applications" button in the toolbar of a Linux VM's window (seamless windows on, agent running) opens the list with each application's icon; a button at the right of the hovered row creates a launcher (for a VM of the local service, or one the app runs itself; not for a remote service).
- Applications start without arguments or files. This needs the cakeagent shipped with this version (`seamless apps`/`launch`).

### `agent`: show, install and update a VM's cakeagent

`caked agent` and `cakectl agent` manage the cakeagent of a running VM from the command line, without Caker.app's "Install agent" / "Update agent" button. `caked` acts on the VMs of this host, `cakectl` on those of the `caked` it connects to (the same `Info` and `InstallAgent` calls the app makes).

```bash
cakectl agent version myvm      # the agent version in the guest, next to the one this build installs
cakectl agent install myvm      # always installs the agent (over SSH), even if it is already there
cakectl agent update myvm       # installs only when the guest runs another version
cakectl agent update --force myvm
caked agent update myvm --ssh-timeout 60
```

- The VM must be running: `install` and `update` go through SSH, `version` asks the agent itself. For a stopped VM, `version` says so instead of failing.
- `version` prints `agent <version> is up to date`, or the installed version next to this build's when `update` is needed; with `--json` the output carries `version`, `expected` and `upToDate`. An empty version means the agent is not installed or not answering.
- `install` and `update` exit non-zero when the installation fails (VM stopped, SSH unreachable…). `update` does nothing and succeeds when the agent already has the right version; `--force` reinstalls anyway.
- `--ssh-timeout <seconds>` (30 by default) is how long the host waits for the guest's SSH server. For `cakectl`, `--timeout` stays the connection timeout to `caked`.
- Installing restarts the agent's service in the guest: wait a few seconds before running `version` again.

## Notes

- Some commands are internal or hidden in help output on `caked` (`vmrun`, some `networks` subcommands).
- Exact flags/options are defined in the corresponding `*Options` types and command files.
- If the `caked` service is already active, do not run `caked` commands directly; use `cakectl` to interact with the running service.

## Examples

### Basic VM Operations
```bash
# Create and start a VM
cakectl launch myvm --image ubuntu:22.04

# List running VMs
cakectl list

# Execute command in VM
cakectl exec myvm -- ls -la

# Stop VM
cakectl stop myvm
```

### Image Management
```bash
# Pull an image
cakectl pull ubuntu:22.04

# List local images
cakectl image list

# Push custom image
cakectl push myregistry.com/myimage:latest
```

## Disk formats: raw and ASIF

Caker supports two root-disk image formats, selected with `--disk-format` / `-f` on `build` and `launch`:

| Format | Value | Host requirement | Description |
| --- | --- | --- | --- |
| Raw | `raw` | Any supported macOS | Flat disk image resized by extending the file. Default on hosts older than macOS 26. |
| ASIF | `asif` | macOS 26 (Tahoe) or later | Apple Sparse Image Format, created and managed with `diskutil image`. Space-efficient — the file only occupies the blocks actually written by the guest. **Default on macOS 26+.** |

```bash
# Create a VM with an ASIF root disk (macOS 26+, default there)
cakectl build myvm --disk-size 40 --disk-format asif ubuntu:noble

# Force the raw format
cakectl build myvm --disk-size 40 --disk-format raw ubuntu:noble
```

Notes:

- ASIF requires macOS 26 or later on the **host**. On older hosts the format is unavailable and `raw` is used.
- Caker recognizes an ASIF disk by its `.asif` extension **or** its `shdw` magic header, so an existing ASIF image is detected regardless of its file name.
- Growing a disk with `configure --disk-size <GiB>` uses `diskutil image resize` for ASIF disks and file truncation for raw disks. The VM must be stopped first. Shrinking is not supported.

### ⚠️ ASIF disk resize is not available from the command line in the App Store (sandboxed) version

The App Store version of Caker runs inside the macOS App Sandbox, which prevents the `caked`/`cakectl` command-line interface and the background service from invoking `diskutil image resize`. Attempting to resize an ASIF disk from the CLI fails with:

```text
Resize disk is not available in sandboxed mode with command line interface, ...
```

To resize an ASIF disk in the sandboxed version you can either:

1. **Use the Caker application** — resizing from the VM settings UI works normally, or
2. **Run the `diskutil` command manually** in Terminal (with the VM stopped):

```bash
diskutil image resize --size=<new-size>G "$(caked home)/vms/<vm-name>.cakedvm/disk.img"
```

When the resize is refused, the Caker application displays the exact command to run for your VM. Raw disks and the direct-download build are not affected — `configure --disk-size` works normally there.

## Spawning from an existing disk

`spawn` and `spawn-start` register a new VM that boots directly from an **existing** disk — a raw image file you already have, or a physical block device (`/dev/diskN`). No image is downloaded or converted, and cloud-init does not run by default.

### When to use `spawn` vs `build`

| | `build` / `launch` | `spawn` / `spawn-start` |
| --- | --- | --- |
| Root disk | Downloaded / converted from URL | Provided by you (image or block device) |
| cloud-init | Runs on first boot | Off by default; opt in with `--use-cloud-init` |
| Typical use | Fresh Linux/macOS VMs from cloud images | Pre-configured images, physical disks, migrated VMs |

### Syntax

```text
caked spawn [options] <name> <root-disk>
caked spawn-start [options] <name> <root-disk>
```

`<root-disk>` can be:

- An absolute or `~`-expanded path to a raw disk image (`/path/to/disk.img`)
- A physical block device (`/dev/disk4`) — requires macOS 14 or later

### Options

| Flag | Default | Description |
| --- | --- | --- |
| `-c, --cpus <num>` | `1` | Number of vCPUs |
| `-m, --memory <MB>` | `512` | RAM in megabytes |
| `--os <linux\|darwin>` | `linux` | Guest OS type |
| `--disk <path>` | — | Additional attached disk (repeatable) |
| `-u, --user <name>` | `admin` | Username caked uses to connect to the guest (exec/sh) |
| `-w, --password <pass>` | — | Password for the guest user |
| `--nvram <path>` | — | Existing NVRAM / auxiliary-storage file to copy (required for macOS on Apple Silicon when not auto-fetched) |
| `-a, --autostart` | off | Start VM automatically at boot |
| `-t, --nested` | off | Enable nested virtualisation |
| `--suspendable` | off | Optimise for VM suspension (macOS guests) |
| `-p, --publish <spec>` | — | Port forwarding, docker syntax (repeatable) |
| `-v, --mount <spec>` | — | Virtio-FS directory share (repeatable) |
| `-n, --network <spec>` | — | Network interface (repeatable) |
| `--bridged` | off | Add one bridged network interface |
| `--net.ifnames <bool>` | `true` | Use predictable interface names (eth0 → enp…) |
| `--display <WxH>` | `1024x768` | Guest screen resolution |
| `--socket <url>` | — | Virtio socket (repeatable) |
| `--console <url>` | — | Serial console URL |
| `--use-cloud-init` | off | Run cloud-init on first boot (Linux only) |

`spawn-start` also accepts `--wait-ip-timeout <seconds>` (default `180`).

#### NVRAM behaviour

| Platform | `--nvram` provided | `--nvram` omitted |
| --- | --- | --- |
| Linux (any arch) | ignored — fresh EFI variable store is always created | fresh EFI variable store created |
| macOS (Apple Silicon) | provided file is copied as the VM's auxiliary storage | hardware model fetched from Apple metadata; fresh auxiliary storage created automatically |

#### cloud-init when using `--use-cloud-init`

When `--use-cloud-init` is passed (Linux only), the following additional options become meaningful:

| Flag | Description |
| --- | --- |
| `-i, --ssh-authorized-key <path>` | SSH authorized-key file to inject |
| `-g, --main-group <name>` | Primary group for the user (default `adm`) |
| `-o, --other-group <name>` | Additional groups (default `sudo`, repeatable) |
| `-k, --clear-password` | Allow password-based SSH login |
| `--cloud-init <path\|url\|->`| Custom user-data file or URL (`-` for stdin) |
| `--network-config <path>` | Custom cloud-init network-config file |

Without `--use-cloud-init`, none of these options have any effect — they are accepted but ignored.

### Spawn examples

```bash
# Register a VM from a raw image, 2 vCPUs, 2 GiB RAM
caked spawn myvm ~/images/ubuntu-24.04.raw -c 2 -m 2048

# Register and immediately start, with NAT network and port forwarding
caked spawn-start myvm ~/images/ubuntu-24.04.raw \
  -c 4 -m 4096 \
  --network nat \
  -p 2222:22/tcp

# Boot from a physical disk, specifying the guest credentials for exec/sh
caked spawn diskvm /dev/disk4 --os linux -c 2 -m 4096 -u ubuntu -w secret

# macOS guest from an existing disk — copy its NVRAM (Apple Silicon)
caked spawn macosvm ~/vms/macos.img --os darwin -c 4 -m 8192 \
  --nvram ~/vms/macos.nvram

# macOS guest — let caked fetch the hardware model and create NVRAM automatically
caked spawn macosvm ~/vms/macos.img --os darwin -c 4 -m 8192

# Spawn with cloud-init enabled and a custom SSH key
caked spawn webvm ~/images/ubuntu-24.04.raw \
  -c 2 -m 2048 -u ubuntu -w secret \
  --use-cloud-init -i ~/.ssh/id_ed25519.pub
```

### Physical block device (`/dev/diskN`)

When `<root-disk>` points to a block device rather than an image file, caked:

1. Checks whether any volumes on the disk are currently mounted.
2. If mounted, prompts to unmount them automatically (GUI) or aborts with an error message (daemon/headless mode) — you must run `diskutil unmountDisk /dev/diskN` manually first.
3. Opens the device with an **exclusive lock** (`O_EXLOCK`) in read-write mode.
4. Passes the open file descriptor to Apple's `Virtualization.framework` as a `VZDiskBlockDeviceStorageDeviceAttachment`.

The lock is held for the entire lifetime of the VM, preventing macOS from re-mounting the disk while the VM is running.

> **Note:** Attaching physical block devices requires macOS 14 (Sonoma) or later and is **not supported in the App Store version**. The App Sandbox cannot acquire the exclusive lock (`O_EXLOCK`) required to open a block device safely. Use the direct-download build if you need raw disk access.

### Taking ownership of a physical device

macOS block devices (`/dev/diskN`) are owned by `root:operator` with mode `0660`. Ordinary users cannot open them read-write without additional privileges.

If caked reports a **permission denied** error for a block device, you have two options:

#### Option A — join the `operator` group (persistent, recommended)

```bash
sudo dseditgroup -o edit -a "$USER" -t user operator
```

Log out and back in (or start a new shell session) for the group membership to take effect. After that, every `/dev/diskN` device is accessible to you without `sudo`, and you never need to repeat this step.

#### Option B — change the device owner (per-session, resets on reboot)

```bash
sudo chown "$USER" /dev/disk4
```

This changes ownership of the specific node to your user. The change is **not persistent** — macOS resets device ownership on reboot or when the disk is reconnected.

#### Which option to choose

| | Option A (operator group) | Option B (chown) |
| --- | --- | --- |
| Persistent | Yes | No (resets on reboot / reconnect) |
| Scope | All block devices | One device at a time |
| Effort | Once per user account | Every time the disk is reconnected |
| Recommended | Yes | Quick one-off testing |

After granting access with either option, retry the `spawn` or `spawn-start` command — no other changes are needed.

</div>

{% include lang-toggle.html %}
