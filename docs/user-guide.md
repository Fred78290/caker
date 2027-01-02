---
layout: default
title: User Guide
nav_order: 1
---

<!-- markdownlint-disable MD033 MD024 -->

<div class="lang-fr" style="display:none" markdown="1">

# Guide utilisateur

Ce guide explique, tâche par tâche, les commandes les plus utiles de Caker. Pour la liste complète des options, voir le [Résumé des commandes](command-summary) ou tapez `cakectl help <commande>`.

> 🆕 signale une commande ou une option plus récente que la version publiée **1.0.3849** : elle arrive avec la version suivante. `cakectl --version` affiche la vôtre.

## Sommaire

- [Installer Caker](#fr-install)
- [Votre première VM](#fr-first)
- [Gérer ses VM](#fr-manage)
- [Travailler dans une VM](#fr-inside)
- [Choisir une image](#fr-images)
- [Installer macOS, Linux ou Windows depuis un installateur](#fr-autoinstall)
- [Réseaux, ports et dossiers partagés](#fr-network)
- [Plusieurs VM ensemble](#fr-multi)
- [Modèles, sauvegarde et partage](#fr-share)
- [Fenêtres et applications Linux sur le Mac](#fr-seamless)
- [Interface web et accès à distance](#fr-remote)
- [Entretien et dépannage](#fr-maintenance)

<a name="fr-install"></a>

## Installer Caker

Il faut macOS 15 ou plus récent. Les invités macOS exigent un Mac Apple Silicon.

Caker se compose de trois éléments :

- **Caker.app** : l'application graphique ;
- **caked** : le service qui fait tourner les VM ;
- **cakectl** : la commande qui pilote ce service.

Téléchargez la [dernière version](https://github.com/Fred78290/caker/releases/latest).

**Avec `Caker.pkg` (recommandé)** : l'installateur place l'application, ajoute les commandes au `PATH`, installe le service et demande une phrase secrète. Ouvrez ensuite un nouveau terminal.

> ⚠️ Le service installé par le paquet écoute aussi sur le réseau : port 5101 (pour `cakectl`) et port 8443 (API REST et interface web). Choisissez une vraie phrase secrète.

**Avec `Caker.dmg`** : glissez Caker.app dans Applications, puis ajoutez les commandes au `PATH` (ligne à mettre dans `~/.zprofile`) :

```bash
export PATH="$PATH:/Applications/Caker.app/Contents/PlugIns/cakectl.app/Contents/MacOS:/Applications/Caker.app/Contents/PlugIns/caked.app/Contents/MacOS"
```

Installez enfin le service (il n'écoute alors que sur ce Mac) :

```bash
caked service install
```

Vérifiez que tout répond :

```bash
caked service status
```

```bash
cakectl list
```

**La règle à retenir** : quand le service tourne, utilisez `cakectl`. `caked` sert à gérer le service et aux quelques opérations qui n'existent que localement (fichiers de ce Mac, import, enregistrement).

Aide et formats :

```bash
cakectl help launch
```

```bash
cakectl list --json
```

La version de l'App Store fonctionne dans un bac à sable et a des [limitations](sandbox).

<a name="fr-first"></a>

## Votre première VM

```bash
cakectl aliases
```

```bash
cakectl launch demo --alias ubuntu2604 --cpus 4 --memory 4096 --disk-size 20
```

```bash
cakectl sh demo
```

- `aliases` liste les images prêtes à l'emploi ;
- `launch` crée la VM **et** la démarre (`build` la crée sans la démarrer) ;
- `sh` ouvre un shell dans la VM.

Par défaut une VM a 1 CPU, 512 Mo de mémoire et 10 Go de disque : indiquez toujours `--cpus`, `--memory` (en Mo) et `--disk-size` (en Go) si vous voulez travailler dedans.

Le compte créé s'appelle `admin`, sans mot de passe. Pour en définir un, ou pour installer votre clé SSH :

```bash
cakectl launch demo2 --alias ubuntu2604 --user moi --password 'un-mot-de-passe' --ssh-authorized-key ~/.ssh/id_ed25519.pub
```

Pour configurer la VM au premier démarrage avec un fichier cloud-init :

```bash
cakectl launch demo3 --alias ubuntu2604 --cloud-init ./user-data.yaml
```

<a name="fr-manage"></a>

## Gérer ses VM

| Besoin | Commande |
| --- | --- |
| Lister les VM | `cakectl list` |
| Voir l'état, l'adresse IP et les ressources | `cakectl infos demo` |
| Démarrer | `cakectl start demo` |
| Arrêter proprement | `cakectl stop demo` |
| Forcer l'arrêt | `cakectl stop demo --force` |
| Tout arrêter | `cakectl stop --all` |
| 🆕 Redémarrer (avant : `stop` puis `start`) | `cakectl restart demo` |
| Suspendre (VM créée avec `--suspendable`) | `cakectl suspend demo` |
| Attendre l'adresse IP | `cakectl waitip demo --wait 60` |
| Copier une VM | `cakectl duplicate demo demo-copie` |
| Renommer | `cakectl rename demo web` |
| Supprimer (définitif) | `cakectl delete demo` |

Modifier une VM (arrêtez-la d'abord ; un disque peut grandir, pas rétrécir) :

```bash
cakectl configure demo --cpus 8 --memory 8192 --disk-size 40
```

Démarrer la VM automatiquement avec le Mac :

```bash
cakectl configure demo --autostart true
```

<a name="fr-inside"></a>

## Travailler dans une VM

Ouvrir un shell :

```bash
cakectl sh demo
```

🆕 Le shell utilise le compte de la VM (et non plus `root`). Pour un autre compte :

```bash
cakectl sh --user root demo
```

Exécuter une commande (tout ce qui suit `--` est la commande) :

```bash
cakectl exec demo -- uname -a
```

```bash
cakectl exec demo -- sudo apt update
```

Ouvrir l'écran de la VM (VNC) :

```bash
cakectl vnc demo
```

🆕 Mettre à jour l'agent Caker installé dans la VM :

```bash
cakectl agent update demo
```

<a name="fr-images"></a>

## Choisir une image

**Le catalogue**, le plus simple :

```bash
cakectl aliases
```

```bash
cakectl launch web --alias fedora44 --cpus 2 --memory 4096
```

**Les serveurs d'images** (`ubuntu`, `images`, `canonical` sont déjà déclarés) :

```bash
cakectl remote list
```

```bash
cakectl image list images
```

```bash
cakectl launch deb images:debian/13/cloud
```

**Une URL** d'image cloud :

```bash
cakectl launch web2 https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img
```

**Un registre OCI** :

```bash
cakectl launch dev ocis://ghcr.io/cirruslabs/ubuntu:latest
```

<a name="fr-conteneurs"></a>

**Une image de conteneur (Docker)** : `oci://` et `ocis://` désignent aussi bien une image de VM (Tart, Caker), qui contient son disque et son noyau, qu'une image de conteneur ordinaire. Pour cette dernière, Caker construit le disque racine à partir des couches de l'image et démarre la VM avec un **noyau Linux séparé**, comme le fait Docker. `docker://` est le raccourci pour Docker Hub :

```bash
cakectl launch web docker://nginx:alpine --publish 8080:80
```

```bash
cakectl launch db docker://postgres:17 -e POSTGRES_PASSWORD=secret --disk-size 20
```

- **Noyau** : par défaut celui de [Kata Containers](https://github.com/kata-containers/kata-containers), téléchargé une fois (environ 300 Mo) puis conservé dans `<CAKE_HOME>/kernels`. `--kernel` (et au besoin `--initrd`, `--kernel-cmdline`) en choisit un autre, ou bien le fichier `<CAKE_HOME>/kernels/vmlinux-arm64` (`vmlinux-amd64` sur Intel) le remplace.
- **Démarrage** : l'`ENTRYPOINT`/`CMD` de l'image est lancé avec ses variables, son utilisateur et son répertoire de travail ; `--env`/`-e` en ajoute (dans `compose.yml`, `environment`). La VM reste allumée quand la commande se termine.
- **Accès** : `cakectl sh web` et `cakectl exec`, en `root`. La sortie de la commande de l'image est dans `/var/log/caker-entrypoint.log`, les messages de démarrage dans `console.log` du dossier de la VM.
- **Pas d'écran** : aucun serveur VNC n'est lancé. `cakectl list` donne `container` comme type, et Caker range les conteneurs à part, sous **Conteneurs**, toujours en liste ; leur fenêtre affiche le shell de l'agent. L'interface web et l'application iPhone/iPad/Apple TV ne proposent pas de console pour eux, et l'API REST les donne comme `container`.
- **Limites** : pas de cloud-init (`--cloud-init`, `--user` et `--password` sont ignorés) ; la taille du disque se choisit à la construction (`--disk-size`, 10 Gio par défaut) ; les couches compressées en zstd ne sont pas prises en charge ; une telle VM ne se publie pas avec `push`.
- **Agent** : il se met à jour comme celui des autres VMs (`cakectl agent update web`, ou le bouton de Caker), avec sa commande `cakeagent update` : la VM doit pouvoir joindre GitHub.

**Un fichier présent sur ce Mac** : `cakectl` le refuse (« URL locale non supportée »), utilisez `caked` :

```bash
caked build disque "qcow2://$HOME/Downloads/image.qcow2" --cpus 2 --memory 4096
```

```bash
cakectl start disque
```

<a name="fr-autoinstall"></a>

## Installer macOS, Linux ou Windows depuis un installateur

`--autoinstall` répond à votre place aux écrans d'installation. Indiquez toujours `--password` **et** `--clear-password` : l'installation automatique se connecte en SSH avec ce mot de passe.

**macOS** (Apple Silicon, au moins 40 Go de disque) :

```bash
cakectl build mac --alias macos26 --autoinstall --password 'un-mot-de-passe' --clear-password --cpus 4 --memory 8192 --disk-size 60
```

**Linux depuis une ISO du catalogue** :

```bash
cakectl build fedora --alias fedora44Server --autoinstall --password 'un-mot-de-passe' --clear-password --cpus 4 --memory 4096 --disk-size 30
```

Avec une ISO Debian, ajoutez `--user` avec un autre nom que `admin`.

**Windows 11** (version à télécharger uniquement ; le nom du fichier ISO doit contenir `windows`, `win11` ou `win10`) :

```bash
caked build win11 "iso://$HOME/Downloads/Win11_Arm64.iso" --autoinstall --password 'un-mot-de-passe' --clear-password --cpus 4 --memory 8192 --disk-size 64
```

**Vos propres fichiers** ISO ou IPSW s'utilisent de la même façon avec `caked build` et une URL `iso://` ou `ipsw://`.

Démarrez ensuite la VM avec `cakectl start`. Pour les modèles d'installation, les variables `--var`, relancer une installation (`provision`) ou enregistrer la vôtre (`caked record`), voir [Provisioning et enregistrement](provisioning).

<a name="fr-network"></a>

## Réseaux, ports et dossiers partagés

Sans option, une VM accède à Internet par un réseau partagé. 🆕 Ce réseau s'appelle `default` : les VM qui s'y trouvent se voient entre elles et répondent au nom `<vm>.compose.internal`.

**Publier un port** de la VM sur le Mac :

```bash
cakectl launch web --alias ubuntu2604 --publish 8080:80
```

```bash
cakectl configure web --publish 8443:443/tcp
```

**Partager un dossier** (ajoutez `,ro` pour la lecture seule) :

```bash
cakectl launch dev --alias ubuntu2604 --mount "$HOME/src:/mnt/src"
```

```bash
cakectl mount dev --mount "$HOME/Documents:/mnt/docs,ro"
```

```bash
cakectl umount dev --mount "$HOME/Documents"
```

**Créer son propre réseau** :

```bash
cakectl networks list
```

```bash
cakectl networks create lab --mode shared --gateway 192.168.105.1 --dhcp-end 192.168.105.254 --netmask 255.255.255.0
```

```bash
cakectl networks start lab
```

```bash
cakectl launch node1 --alias ubuntu2604 --network lab
```

🆕 Ajoutez `--dns` à `networks create` pour résoudre les noms des VM sur ce réseau.

`--bridged` relie la VM directement à votre réseau local (choisissez d'abord l'interface dans les réglages avancés de Caker.app).

<a name="fr-multi"></a>

## Plusieurs VM ensemble

### Compose

Un fichier `compose.yml` décrit un groupe de VM, comme avec Docker Compose.

```bash
cakectl compose init
```

```bash
cakectl compose up
```

```bash
cakectl compose ps          # les projets
cakectl compose ps myapp    # les services d'un projet (son `name:` dans compose.yml, ici myapp)
```

```bash
cakectl compose down
```

Supprimer le projet et ses VM :

```bash
cakectl compose rm --stop
```

Voir aussi `cakectl compose ls` et `cakectl compose edit <projet>`.

🆕 Des modèles prêts à l'emploi (LAMP, PostgreSQL, Redis, k3s, Gitea…) :

```bash
cakectl compose library list
```

```bash
cakectl compose library clone lamp
```

Détails dans [Compose](compose).

### `.cakerenv`

Plus léger, pour décrire les VM d'un projet à la racine de son dossier :

```bash
cakectl init
```

```bash
cakectl up
```

```bash
cakectl down
```

Détails dans [Environnements `.cakerenv`](cakerenv).

<a name="fr-share"></a>

## Modèles, sauvegarde et partage

**Modèle** : préparez une VM une fois, puis créez-en d'autres à partir d'elle.

```bash
cakectl template create demo base-dev
```

```bash
cakectl template list
```

```bash
cakectl launch projet1 template://base-dev
```

**Registre** (GitHub, Docker Hub…) :

```bash
cakectl login ghcr.io --username moi --password-stdin
```

```bash
cakectl push demo ghcr.io/moi/demo:latest
```

```bash
cakectl pull ghcr.io/moi/demo:latest demo-restaure
```

**Importer une VM** d'un autre outil (`multipass`, `vmdk`, `tart`, `utm`, `virtualbuddy`) :

```bash
caked import --from multipass primary primary-caker
```

<a name="fr-seamless"></a>

## Fenêtres et applications Linux sur le Mac

🆕 Une VM Linux peut afficher ses applications comme des fenêtres macOS.

```bash
cakectl launch bureau --alias ubuntu2604 --seamless --cpus 4 --memory 4096
```

```bash
cakectl app list bureau
```

```bash
cakectl app run bureau firefox
```

Créer un lanceur dans `~/Applications` :

```bash
cakectl app create-launcher bureau firefox
```

Pour une VM existante : `cakectl configure <vm> --seamless true`, effectif au prochain démarrage. Détails dans [Fenêtres intégrées](seamless-windows).

<a name="fr-remote"></a>

## Interface web et accès à distance

**Interface web** : avec une installation par `Caker.pkg`, ouvrez <https://localhost:8443/ui> et connectez-vous avec la phrase secrète. Le navigateur signale un certificat auto-signé, c'est attendu.

**Piloter un autre Mac** avec `cakectl` :

🆕 Sur le Mac qui héberge les VM, créez un certificat (un fichier `portable.cakercert`) :

```bash
caked auth create portable --no-icloud
```

Copiez ce fichier par un moyen sûr sur l'autre Mac (il contient une clé privée), puis :

```bash
cakectl --connect tcp://mon-mac.local:5101 --cakercert portable.cakercert list
```

Retirer l'accès :

```bash
caked auth delete portable
```

Avec la version publiée actuelle, copiez plutôt `ca.pem`, `client.pem` et `client.key` (leur emplacement est donné par `caked certificates get`) et utilisez `--ca-cert`, `--tls-cert`, `--tls-key` et `--pass-phrase`.

<a name="fr-maintenance"></a>

## Entretien et dépannage

| Besoin | Commande |
| --- | --- |
| Voir les constructions en cours | `cakectl tasks list` |
| En annuler une | `cakectl tasks cancel <id>` |
| Voir aussi les images en cache | `cakectl list --all` |
| Libérer de la place (caches de plus de 30 jours) | `cakectl purge --entries caches --older-than 30` |
| État du service | `caked service status` |
| Arrêter le service | `caked service stop` |
| Désinstaller le service | `caked service uninstall` |
| Voir les réglages | `cakectl get` |
| 🆕 Changer le réseau par défaut | `cakectl set local.default-network=192.168.40.0/24` |
| 🆕 Chercher une mise à jour | `caked check-update` |

> ⚠️ `purge --entries vms` ou `both` supprime des VM, pas seulement des caches.

En cas de problème, relancez la commande avec `--log-level debug`, puis consultez [Dépannage](troubleshooting) et la [FAQ](faq).

</div>

<div class="lang-en" style="display:block" markdown="1">

# User Guide

This guide walks through the most useful Caker commands, task by task. For every option, see the [Command Summary](command-summary) or type `cakectl help <command>`.

> 🆕 marks a command or option newer than the published release **1.0.3849**: it ships with the next one. `cakectl --version` shows yours.

## Contents

- [Install Caker](#en-install)
- [Your first VM](#en-first)
- [Manage your VMs](#en-manage)
- [Work inside a VM](#en-inside)
- [Choose an image](#en-images)
- [Install macOS, Linux or Windows from an installer](#en-autoinstall)
- [Networks, ports and shared folders](#en-network)
- [Several VMs together](#en-multi)
- [Templates, backup and sharing](#en-share)
- [Linux windows and applications on the Mac](#en-seamless)
- [Web UI and remote access](#en-remote)
- [Housekeeping and troubleshooting](#en-maintenance)

<a name="en-install"></a>

## Install Caker

You need macOS 15 or later. macOS guests need an Apple Silicon Mac.

Caker has three parts:

- **Caker.app**: the graphical application;
- **caked**: the service that runs the VMs;
- **cakectl**: the command that drives that service.

Download the [latest release](https://github.com/Fred78290/caker/releases/latest).

**With `Caker.pkg` (recommended)**: the installer puts the application in place, adds the commands to your `PATH`, installs the service and asks for a passphrase. Then open a new terminal.

> ⚠️ The service installed by the package also listens on the network: port 5101 (for `cakectl`) and port 8443 (REST API and web UI). Choose a real passphrase.

**With `Caker.dmg`**: drag Caker.app to Applications, then add the commands to your `PATH` (put this line in `~/.zprofile`):

```bash
export PATH="$PATH:/Applications/Caker.app/Contents/PlugIns/cakectl.app/Contents/MacOS:/Applications/Caker.app/Contents/PlugIns/caked.app/Contents/MacOS"
```

Then install the service (it only listens on this Mac):

```bash
caked service install
```

Check that everything answers:

```bash
caked service status
```

```bash
cakectl list
```

**The rule to remember**: while the service runs, use `cakectl`. `caked` manages the service and the few operations that only exist locally (files on this Mac, import, recording).

Help and output formats:

```bash
cakectl help launch
```

```bash
cakectl list --json
```

The App Store version runs in a sandbox and has [limitations](sandbox).

<a name="en-first"></a>

## Your first VM

```bash
cakectl aliases
```

```bash
cakectl launch demo --alias ubuntu2604 --cpus 4 --memory 4096 --disk-size 20
```

```bash
cakectl sh demo
```

- `aliases` lists the ready-made images;
- `launch` creates the VM **and** starts it (`build` creates it without starting it);
- `sh` opens a shell in the VM.

By default a VM gets 1 CPU, 512 MB of memory and a 10 GB disk: always give `--cpus`, `--memory` (in MB) and `--disk-size` (in GB) if you want to work in it.

The account created is `admin`, with no password. To set one, or to install your SSH key:

```bash
cakectl launch demo2 --alias ubuntu2604 --user me --password 'a-password' --ssh-authorized-key ~/.ssh/id_ed25519.pub
```

To configure the VM at first boot with a cloud-init file:

```bash
cakectl launch demo3 --alias ubuntu2604 --cloud-init ./user-data.yaml
```

<a name="en-manage"></a>

## Manage your VMs

| Task | Command |
| --- | --- |
| List VMs | `cakectl list` |
| See state, IP address and resources | `cakectl infos demo` |
| Start | `cakectl start demo` |
| Stop cleanly | `cakectl stop demo` |
| Force stop | `cakectl stop demo --force` |
| Stop everything | `cakectl stop --all` |
| 🆕 Restart (before that: `stop` then `start`) | `cakectl restart demo` |
| Suspend (VM created with `--suspendable`) | `cakectl suspend demo` |
| Wait for the IP address | `cakectl waitip demo --wait 60` |
| Copy a VM | `cakectl duplicate demo demo-copy` |
| Rename | `cakectl rename demo web` |
| Delete (permanent) | `cakectl delete demo` |

Change a VM (stop it first; a disk can grow, not shrink):

```bash
cakectl configure demo --cpus 8 --memory 8192 --disk-size 40
```

Start the VM automatically with the Mac:

```bash
cakectl configure demo --autostart true
```

<a name="en-inside"></a>

## Work inside a VM

Open a shell:

```bash
cakectl sh demo
```

🆕 The shell runs as the VM's account (no longer as `root`). For another account:

```bash
cakectl sh --user root demo
```

Run one command (everything after `--` is the command):

```bash
cakectl exec demo -- uname -a
```

```bash
cakectl exec demo -- sudo apt update
```

Open the VM's screen (VNC):

```bash
cakectl vnc demo
```

🆕 Update the Caker agent installed in the VM:

```bash
cakectl agent update demo
```

<a name="en-images"></a>

## Choose an image

**The catalog**, the simplest way:

```bash
cakectl aliases
```

```bash
cakectl launch web --alias fedora44 --cpus 2 --memory 4096
```

**Image servers** (`ubuntu`, `images` and `canonical` are already declared):

```bash
cakectl remote list
```

```bash
cakectl image list images
```

```bash
cakectl launch deb images:debian/13/cloud
```

**A cloud image URL**:

```bash
cakectl launch web2 https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img
```

**An OCI registry**:

```bash
cakectl launch dev ocis://ghcr.io/cirruslabs/ubuntu:latest
```

<a name="en-containers"></a>

**A container (Docker) image**: `oci://` and `ocis://` name a VM image (Tart, Caker), which holds its disk and its kernel, as well as an ordinary container image. For the latter, Caker builds the root disk from the image's layers and boots the VM with a **separate Linux kernel**, as Docker does. `docker://` is the shorthand for Docker Hub:

```bash
cakectl launch web docker://nginx:alpine --publish 8080:80
```

```bash
cakectl launch db docker://postgres:17 -e POSTGRES_PASSWORD=secret --disk-size 20
```

- **Kernel**: by default the [Kata Containers](https://github.com/kata-containers/kata-containers) one, downloaded once (about 300 MB) and kept in `<CAKE_HOME>/kernels`. `--kernel` (with `--initrd` and `--kernel-cmdline` if needed) picks another one, or the file `<CAKE_HOME>/kernels/vmlinux-arm64` (`vmlinux-amd64` on Intel) replaces it.
- **Start**: the image's `ENTRYPOINT`/`CMD` runs with its variables, user and working directory; `--env`/`-e` adds variables (`environment` in `compose.yml`). The VM stays up when the command ends.
- **Access**: `cakectl sh web` and `cakectl exec`, as `root`. The output of the image's command is in `/var/log/caker-entrypoint.log`, the boot messages in `console.log` in the VM's folder.
- **No screen**: no VNC server is started. `cakectl list` reports `container` as the type, and Caker lists containers apart, under **Containers**, always as a list; their window shows the agent's shell. The web UI and the iPhone/iPad/Apple TV app offer no console for them, and the REST API reports them as `container`.
- **Limits**: no cloud-init (`--cloud-init`, `--user` and `--password` are ignored); the disk size is chosen at build time (`--disk-size`, 10 GiB by default); zstd compressed layers are not supported; such a VM can't be pushed.
- **Agent**: updated like that of any VM (`cakectl agent update web`, or Caker's button), with its `cakeagent update` command: the VM must be able to reach GitHub.

**A file on this Mac**: `cakectl` refuses it ("local URL is not supported"), use `caked`:

```bash
caked build mydisk "qcow2://$HOME/Downloads/image.qcow2" --cpus 2 --memory 4096
```

```bash
cakectl start mydisk
```

<a name="en-autoinstall"></a>

## Install macOS, Linux or Windows from an installer

`--autoinstall` answers the installer screens for you. Always give `--password` **and** `--clear-password`: the unattended install logs in over SSH with that password.

**macOS** (Apple Silicon, at least 40 GB of disk):

```bash
cakectl build mac --alias macos26 --autoinstall --password 'a-password' --clear-password --cpus 4 --memory 8192 --disk-size 60
```

**Linux from a catalog ISO**:

```bash
cakectl build fedora --alias fedora44Server --autoinstall --password 'a-password' --clear-password --cpus 4 --memory 4096 --disk-size 30
```

With a Debian ISO, add `--user` with a name other than `admin`.

**Windows 11** (direct download version only; the ISO file name must contain `windows`, `win11` or `win10`):

```bash
caked build win11 "iso://$HOME/Downloads/Win11_Arm64.iso" --autoinstall --password 'a-password' --clear-password --cpus 4 --memory 8192 --disk-size 64
```

**Your own** ISO or IPSW files work the same way with `caked build` and an `iso://` or `ipsw://` URL.

Then start the VM with `cakectl start`. For install templates, `--var` variables, running an install again (`provision`) or recording your own (`caked record`), see [Provisioning & Recording](provisioning).

<a name="en-network"></a>

## Networks, ports and shared folders

With no option, a VM reaches the Internet through a shared network. 🆕 That network is called `default`: VMs on it reach each other and answer to `<vm>.compose.internal`.

**Publish a port** of the VM on the Mac:

```bash
cakectl launch web --alias ubuntu2604 --publish 8080:80
```

```bash
cakectl configure web --publish 8443:443/tcp
```

**Share a folder** (add `,ro` for read-only):

```bash
cakectl launch dev --alias ubuntu2604 --mount "$HOME/src:/mnt/src"
```

```bash
cakectl mount dev --mount "$HOME/Documents:/mnt/docs,ro"
```

```bash
cakectl umount dev --mount "$HOME/Documents"
```

**Create your own network**:

```bash
cakectl networks list
```

```bash
cakectl networks create lab --mode shared --gateway 192.168.105.1 --dhcp-end 192.168.105.254 --netmask 255.255.255.0
```

```bash
cakectl networks start lab
```

```bash
cakectl launch node1 --alias ubuntu2604 --network lab
```

🆕 Add `--dns` to `networks create` to resolve VM names on that network.

`--bridged` puts the VM directly on your local network (pick the interface in Caker.app's advanced settings first).

<a name="en-multi"></a>

## Several VMs together

### Compose

A `compose.yml` file describes a group of VMs, as with Docker Compose.

```bash
cakectl compose init
```

```bash
cakectl compose up
```

```bash
cakectl compose ps          # the projects
cakectl compose ps myapp    # the services of a project (its `name:` in compose.yml, here myapp)
```

```bash
cakectl compose down
```

Delete the project and its VMs:

```bash
cakectl compose rm --stop
```

See also `cakectl compose ls` and `cakectl compose edit <project>`.

🆕 Ready-made templates (LAMP, PostgreSQL, Redis, k3s, Gitea…):

```bash
cakectl compose library list
```

```bash
cakectl compose library clone lamp
```

More in [Compose](compose).

### `.cakerenv`

A lighter way to describe a project's VMs at the root of its folder:

```bash
cakectl init
```

```bash
cakectl up
```

```bash
cakectl down
```

More in [`.cakerenv` environments](cakerenv).

<a name="en-share"></a>

## Templates, backup and sharing

**Template**: prepare a VM once, then create others from it.

```bash
cakectl template create demo dev-base
```

```bash
cakectl template list
```

```bash
cakectl launch project1 template://dev-base
```

**Registry** (GitHub, Docker Hub…):

```bash
cakectl login ghcr.io --username me --password-stdin
```

```bash
cakectl push demo ghcr.io/me/demo:latest
```

```bash
cakectl pull ghcr.io/me/demo:latest demo-restored
```

**Import a VM** from another tool (`multipass`, `vmdk`, `tart`, `utm`, `virtualbuddy`):

```bash
caked import --from multipass primary primary-caker
```

<a name="en-seamless"></a>

## Linux windows and applications on the Mac

🆕 A Linux VM can show its applications as macOS windows.

```bash
cakectl launch desktop --alias ubuntu2604 --seamless --cpus 4 --memory 4096
```

```bash
cakectl app list desktop
```

```bash
cakectl app run desktop firefox
```

Create a launcher in `~/Applications`:

```bash
cakectl app create-launcher desktop firefox
```

For an existing VM: `cakectl configure <vm> --seamless true`, applied at the next start. More in [Seamless windows](seamless-windows).

<a name="en-remote"></a>

## Web UI and remote access

**Web UI**: after a `Caker.pkg` install, open <https://localhost:8443/ui> and sign in with the passphrase. The browser warns about a self-signed certificate, which is expected.

**Drive another Mac** with `cakectl`:

🆕 On the Mac that hosts the VMs, create a certificate (a `laptop.cakercert` file):

```bash
caked auth create laptop --no-icloud
```

Copy that file to the other Mac by a safe route (it holds a private key), then:

```bash
cakectl --connect tcp://my-mac.local:5101 --cakercert laptop.cakercert list
```

Remove the access:

```bash
caked auth delete laptop
```

With the currently published release, copy `ca.pem`, `client.pem` and `client.key` instead (`caked certificates get` shows where they are) and use `--ca-cert`, `--tls-cert`, `--tls-key` and `--pass-phrase`.

<a name="en-maintenance"></a>

## Housekeeping and troubleshooting

| Task | Command |
| --- | --- |
| See builds in progress | `cakectl tasks list` |
| Cancel one | `cakectl tasks cancel <id>` |
| Also list cached images | `cakectl list --all` |
| Free space (caches older than 30 days) | `cakectl purge --entries caches --older-than 30` |
| Service status | `caked service status` |
| Stop the service | `caked service stop` |
| Uninstall the service | `caked service uninstall` |
| Show settings | `cakectl get` |
| 🆕 Change the default network | `cakectl set local.default-network=192.168.40.0/24` |
| 🆕 Look for an update | `caked check-update` |

> ⚠️ `purge --entries vms` or `both` deletes VMs, not only caches.

If something fails, run the command again with `--log-level debug`, then see [Troubleshooting](troubleshooting) and the [FAQ](faq).

</div>

{% include lang-toggle.html %}
