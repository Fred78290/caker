---
layout: default
title: Cheat Sheet
nav_order: 9
---

<!-- markdownlint-disable MD033 MD024 -->

<div class="lang-fr" style="display:none" markdown="1">

# Pense-bête

Référence rapide des commandes pour les opérations quotidiennes courantes.

> ⚠️ Si le service `caked` est actif, n'utilisez pas `caked` directement. Utilisez les commandes `cakectl` contre le service en cours d'exécution. Exception : `cakectl` refuse les fichiers de ce Mac (ISO, IPSW, images disque), qui se construisent avec `caked build`.

## Cycle de vie des VM (`cakectl`)

- Lister les VM :
  - `cakectl list`
- Obtenir les détails d'une VM :
  - `cakectl infos <vm-name>`
- Démarrer / arrêter / redémarrer :
  - `cakectl start <vm-name>`
  - `cakectl stop <vm-name>`
  - `cakectl restart <vm-name>` *(après la version 1.0.3849 ; avant : `stop` puis `start`)*
- Lancer une nouvelle VM :
  - `cakectl launch ...`

## Authentification pour la webui (`cakectl certificate`)

- Lister les certificats enregistrés :
  - `cakectl certificate list`
- Ajouter un certificat (depuis un fichier ou stdin) :
  - `cakectl certificate add --name <name> <cert.pem>`
  - `cat cert.pem | cakectl certificate add --name <name>`
- Obtenir un certificat (affiche le PEM) :
  - `cakectl certificate get <fingerprint-or-name>`
- Supprimer un certificat :
  - `cakectl certificate delete <fingerprint-or-name>`

## Certificats clients gRPC (`cakectl auth` / `caked auth`)

Certificats signés par l'autorité de certification de `caked`, pour connecter `cakectl` (ou Caker.app, ou l'app iOS) à un service distant en TLS mutuel. Un service qui écoute en TLS avec ses propres certificats et sans phrase de passe n'accepte que son certificat client (`certs/client.pem`) et ces certificats, tant qu'ils ne sont ni supprimés ni expirés. La révocation ne s'applique que si le `--ca-cert` du **service** (`caked service listen`) contient exactement l'autorité de `caked` (`ca.pem` ou une copie identique, reconnue à son contenu) ; si on y ajoute une autre autorité, la vérification TLS classique s'applique : tout certificat signé par l'une d'elles est accepté et `auth delete` ne révoque rien. Le `--ca-cert` du client sert seulement à vérifier le serveur et n'y change rien.

Contre un service distant, chaque commande `cakectl` garde les options de connexion (`--connect`, `--ca-cert`, `--tls-cert`, `--tls-key`) d'un client déjà autorisé : le `client.pem` du service ou un certificat émis.

- Créer un certificat (par défaut déposé dans iCloud quand il est disponible, voir plus bas ; avec `--no-icloud`, ou sans iCloud, écrit `<name>.pem`, `<name>.key` et `ca.pem` dans le répertoire courant ou `--output` ; `ca` est un nom réservé) :
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth create <name> [--days 365] [--output <dir>] [--force]`
  - `caked auth create <name> ...` (sur la machine du service, sans passer par lui)
- Le remettre à l'app iOS par iCloud (par défaut quand iCloud est disponible, `--no-icloud` pour s'en passer) : écrit `<name>.cakerauth` dans le conteneur iCloud `iCloud.com.aldunelabs.caker` (sinon dans `iCloud Drive/Caker`), chiffré avec un code d'appairage `XXXX-XXXX-XXXX` affiché une seule fois ; `<name>.cakercert` (certificat, clé et CA dans un seul fichier PEM, que Caker sur iPhone/iPad et Mac importe d'un coup, et que `cakectl --connect <adresse> --cakercert <fichier>` accepte à la place de `--ca-cert/--tls-cert/--tls-key`) est écrit aussi, dans `-o/--output/--dir` ou le répertoire courant :
  - `cakectl ... auth create <name> [--dir <répertoire>] [--no-icloud] [--icloud-dir <répertoire>] [--passphrase <phrase>] [--no-encryption]`
  - Sur le téléphone : choisir le service, tirer pour rafraîchir la liste iCloud, choisir le certificat, taper le code. `--icloud-dir`, `--passphrase` et `--no-encryption` demandent explicitement iCloud (jamais remplacé par des fichiers PEM, erreur si iCloud manque) et sont incompatibles avec `--no-icloud`. Sans iCloud disponible, `auth create` écrit les fichiers PEM comme avant. `--passphrase` choisit sa propre phrase (8 caractères minimum), `--no-encryption` écrit la clé en clair dans iCloud (déconseillé). `CAKER_ICLOUD_AUTH_DIR` remplace le dossier pour toutes les commandes `auth` ; `auth list` marque les certificats dont le fichier attend dans iCloud et `auth delete` le supprime.
  - L'Apple TV n'a pas iCloud Drive : une copie du certificat est aussi conservée dans le stockage clé-valeur d'iCloud, et l'app TV (même compte iCloud) le propose sous **Importer depuis iCloud…**. Un certificat fait avec `--no-encryption` y va aussi, clé privée lisible ; aucun avec `--icloud-dir` ; `auth delete` le supprime aussi. Un iPhone ou un iPad y envoie aussi les certificats qu'il propose sous **Importer depuis iCloud…** : ouvrez cet écran une fois pour un certificat que la TV n'affiche pas.
- Se connecter avec le nouveau certificat :
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert <name>.pem --tls-key <name>.key list`
- Lister :
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth list`
- Supprimer (les nouvelles connexions sont refusées, celles déjà ouvertes restent ouvertes) :
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth delete <name-or-fingerprint>`

## Accès invité (`cakectl`)

- Exécuter une commande dans l'invité :
  - `cakectl exec <vm-name> -- <command> [args...]`
- Ouvrir un shell invité :
  - `cakectl sh <vm-name>`
- Attendre l'IP :
  - `cakectl waitip <vm-name>`
- Ouvrir l'affichage VNC :
  - `cakectl vnc <vm-name>`

## Images et registre (`cakectl`)

- Liste/info/pull d'image :
  - `cakectl image list <remote>`
  - `cakectl image info <image>`
  - `cakectl image pull <image>`
- Authentification au registre :
  - `cakectl login <host>`
  - `cakectl logout <host>`
- Push/pull d'images de VM :
  - `cakectl pull <image> <name>`
  - `cakectl push <local-name> <remote-name>`

## Réseaux (`cakectl`)

- Lister les réseaux :
  - `cakectl networks list`
- Inspecter un réseau :
  - `cakectl networks infos <network>`
- Créer/démarrer/arrêter :
  - `cakectl networks create ...`
  - `cakectl networks start <network>`
  - `cakectl networks stop <network>`

## Compose (`cakectl compose`)

- Initialiser un projet :
  - `cakectl compose init`
- Démarrer tous les services :
  - `cakectl compose up`
- Démarrer des services spécifiques :
  - `cakectl compose up app database`
- Arrêter tous les services :
  - `cakectl compose down`
- Lister les projets et le nombre de leurs services en cours :
  - `cakectl compose ps`
- Afficher le statut des services d'un projet (son `name:` dans `compose.yml`) :
  - `cakectl compose ps <name>`
- Supprimer et désenregistrer (arrêter d'abord) :
  - `cakectl compose rm --stop`
- Lister tous les projets compose :
  - `cakectl compose ls`
- Utiliser un fichier personnalisé :
  - `cakectl compose up -f ./infra/staging.yml`

## Environnement `.cakerenv` (`cakectl init/up/down`)

- Créer un modèle `.cakerenv` dans le répertoire courant :
  - `cakectl init`
- Créer/démarrer toutes les VM du fichier :
  - `cakectl up`
- Démarrer certaines VM seulement (leurs dépendances ne sont pas démarrées) :
  - `cakectl up app database`
- Arrêter toutes les VM (ordre inverse de `depends-on`) :
  - `cakectl down`
- Utiliser un fichier personnalisé :
  - `cakectl up -f ./envs/dev.cakerenv`
- Référence du format : [Environnements `.cakerenv`](cakerenv)

## Démon local/admin (`caked`)

- Exécuter une commande du démon directement :
  - `caked <command> ...`
- Certificats :
  - `caked certificates get`
  - `caked certificates generate`
- Mode service :
  - `caked service listen --disable-tls` *(activer le trafic sans TLS)*
  - `caked service listen --tcp`  *(activer l'écoute sur tcp)*
  - `caked service listen --rest` *(activer l'API REST LXD)*
  - `caked service listen --rest --web-ui /path/to/webui/dist` *(avec interface Web)*
  - `caked service status`
  - `caked service stop`
- Convertir des images disque :
  - `caked convert source.qcow2 destination.raw`
  - `caked convert --source-format vmdk source.vmdk destination.raw`

## Options globales utiles

- `cakectl --connect <address>`
- `cakectl --disable-tls`
- `cakectl --system`
- `caked --log-level <level>`
- `caked --json`

## Liens vers la documentation

- Groupes de commandes détaillés : [Résumé des commandes](command-summary)
- Dépannage : [Dépannage](troubleshooting)

## Workflows réels

### 1) Créer et démarrer une VM

depuis un registre OCI

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm oci://ghcr.io/example/image:latest
```

depuis https

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img
```

depuis un remote simplestream

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm ubuntu:noble
```

en choisissant le format du disque racine (`asif` est le défaut sur macOS 26+, `raw` sur les hôtes plus anciens — voir [Formats de disque](command-summary#disk-formats-raw-and-asif-fr))

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 --disk-format asif demo-vm ubuntu:noble
```

> ⚠️ Dans la version App Store (sandboxée), le redimensionnement d'un disque **ASIF** avec `configure --disk-size` n'est pas disponible en ligne de commande — utilisez l'application Caker ou exécutez la commande `diskutil image resize` affichée dans le message d'erreur.

### 2) Démarrer une VM existante, attendre l'IP, inspecter le statut

```bash
cakectl start demo-vm
cakectl waitip demo-vm
cakectl infos demo-vm
```

### 3) Ouvrir un shell et exécuter une commande dans l'invité

```bash
cakectl shell demo-vm
cakectl exec demo-vm -- uname -a
```

### 4) Se connecter à l'affichage de la VM via VNC

```bash
cakectl start demo-vm
cakectl vnc demo-vm
```

### 5) Convertir une image QCOW2 ou VMDK en raw

```bash
# QCOW2 (par défaut)
caked convert ubuntu-cloud.qcow2 ubuntu.raw

# VMDK
caked convert --source-format vmdk disk.vmdk disk.raw
```

### 6) Pousser une image de VM locale vers un registre distant

```bash
cakectl login ghcr.io --username <username> --password <password>
cakectl push demo-vm ghcr.io/<owner>/demo-vm:latest
cakectl logout ghcr.io
```

### 7) Créer et gérer un réseau partagé

```bash
cakectl networks create --mode shared --gateway 192.168.105.1 --dhcp-end 192.168.105.254 --netmask 255.255.255.0 shared-dev
cakectl networks start shared-dev
cakectl networks infos shared-dev
cakectl networks stop shared-dev
```

### 8) Créer une VM macOS depuis un IPSW (Setup Assistant automatisé)

Apple Silicon uniquement. Nécessite `--autoinstall` pour déclencher PackerLite. La version macOS est détectée depuis le nom du fichier IPSW ; sinon précisez `--macos-version` — voir [PackerLite](command-summary#packerlite-fr).

Un fichier présent sur ce Mac (ISO, IPSW) se construit avec `caked build` : `cakectl` refuse les fichiers locaux. L'installation automatique se connecte en SSH avec le mot de passe, d'où `--password` et `--clear-password`.

```bash
cakectl build my-macos-vm --user admin --password admin --clear-password --autoinstall \
  https://updates.cdn-apple.com/.../UniversalMac_26.6_25G72_Restore.ipsw
```

```bash
# nom de fichier non standard : version macOS explicite requise
caked build my-macos-vm --user admin --password admin --clear-password --autoinstall --macos-version macos26 "ipsw://$PWD/restore.ipsw"
```

### 9) Créer une VM Linux depuis une ISO non-Ubuntu (provisioning automatisé)

Nécessite `--autoinstall`. Pour Fedora, CentOS Stream, RHEL, openSUSE ou Debian, le template est sélectionné automatiquement depuis le nom du fichier ISO — voir [PackerLite](command-summary#packerlite-fr).

```bash
caked build my-fedora-vm --user admin --password admin --clear-password --autoinstall \
  "iso://$PWD/Fedora-Workstation-Live-x86_64-42.iso"
```

Pour toute autre distribution, `--template` est requis :

```bash
caked build my-linux-vm --user admin --password admin --clear-password --autoinstall \
  --template ./ma-distro.packerlite.yaml "iso://$PWD/ma-distro.iso"
```

</div>

<div class="lang-en" style="display:block" markdown="1">

# Cheat Sheet

Quick command reference for common daily operations.

> ⚠️ If the `caked` service is active, do not use `caked` directly. Use `cakectl` commands against the running service. Exception: `cakectl` refuses files on this Mac (ISO, IPSW, disk images), which are built with `caked build`.

## VM lifecycle (`cakectl`)

- List VMs:
  - `cakectl list`
- Get VM details:
  - `cakectl infos <vm-name>`
- Start / stop / restart:
  - `cakectl start <vm-name>`
  - `cakectl stop <vm-name>`
  - `cakectl restart <vm-name>` *(after release 1.0.3849; before that: `stop` then `start`)*
- Launch a new VM:
  - `cakectl launch ...`

## Authentication for webui (`cakectl certificate`)

- List registered certificates:
  - `cakectl certificate list`
- Add a certificate (from file or stdin):
  - `cakectl certificate add --name <name> <cert.pem>`
  - `cat cert.pem | cakectl certificate add --name <name>`
- Get a certificate (outputs PEM):
  - `cakectl certificate get <fingerprint-or-name>`
- Remove a certificate:
  - `cakectl certificate delete <fingerprint-or-name>`

## gRPC client certificates (`cakectl auth` / `caked auth`)

Certificates signed by `caked`'s CA, to connect `cakectl` (or Caker.app, or the iOS app) to a remote service with mutual TLS. A service listening with TLS, its own certificates and no pass phrase accepts only its own client certificate (`certs/client.pem`) and these certificates, as long as they are neither deleted nor expired. A service that also has a pass phrase accepts both: a client with one of these certificates needs no password, any other client must send the password (a deleted or expired certificate is refused, it doesn't fall back to the password). Revocation applies only when the **service**'s `--ca-cert` (`caked service listen`) holds exactly `caked`'s CA (`ca.pem` or a byte-identical copy, recognized by its content); if another CA is added to it, normal CA verification applies: a certificate signed by any of them is accepted and `auth delete` revokes nothing. The client's `--ca-cert` only verifies the server and does not change this.

Against a remote service, every `cakectl` command keeps the connection options (`--connect`, `--ca-cert`, `--tls-cert`, `--tls-key`) of a client that is already authorized: the service's `client.pem` or an issued certificate.

- Create a certificate (goes to iCloud by default when it is available, see below; with `--no-icloud`, or without iCloud, it writes `<name>.pem`, `<name>.key` and `ca.pem` in the current directory or `--output`; `ca` is a reserved name):
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth create <name> [--days 365] [--output <dir>] [--force]`
  - `caked auth create <name> ...` (on the service's host, without going through it)
- Hand it to the iOS app through iCloud (the default when iCloud is available, `--no-icloud` to skip it): writes `<name>-<fingerprint>.cakerauth` in the `iCloud.com.aldunelabs.caker` iCloud container (else in `iCloud Drive/Caker`), encrypted with a `XXXX-XXXX-XXXX` pairing code printed once; `<name>.cakercert` (certificate, key and CA in one PEM file, imported by Caker on iPhone/iPad and Mac in one go, and accepted by `cakectl --connect <address> --cakercert <file>` instead of `--ca-cert/--tls-cert/--tls-key`) is written too, in `-o/--output/--dir` or the current directory:
  - `cakectl ... auth create <name> [--dir <directory>] [--no-icloud] [--icloud-dir <directory>] [--passphrase <phrase>] [--no-encryption]`
  - On the phone: choose the service, pull to refresh the iCloud list, pick the certificate, type the code. `--icloud-dir`, `--passphrase` and `--no-encryption` ask for iCloud explicitly (never replaced by PEM files, an error when iCloud is missing) and can't be combined with `--no-icloud`. Without iCloud, `auth create` writes the PEM files as before. `--passphrase` chooses your own phrase (8 characters minimum), `--no-encryption` writes the key in clear in iCloud (not recommended). `CAKER_ICLOUD_AUTH_DIR` replaces the folder for every `auth` command; `auth list` marks certificates whose file is waiting in iCloud and `auth delete` removes it.
  - Apple TV has no iCloud Drive: a copy of the certificate is also kept in iCloud key-value storage, and the TV app (same iCloud account) lists it under **Import from iCloud…**. One made with `--no-encryption` goes there too, private key readable; none with `--icloud-dir`; `auth delete` removes it too. An iPhone or iPad also sends there the certificates it lists under **Import from iCloud…**, so open that screen once for one the TV doesn't show.
- Connect with the new certificate:
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert <name>.pem --tls-key <name>.key list`
- List:
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth list`
- Delete (new connections are refused, and the service closes a connection that is already open within a few seconds):
  - `cakectl --connect tcp://<host>:5101 --ca-cert ca.pem --tls-cert client.pem --tls-key client.key auth delete <name-or-fingerprint>`

## Guest access (`cakectl`)

- Run one command in guest:
  - `cakectl exec <vm-name> -- <command> [args...]`
- Open guest shell:
  - `cakectl sh <vm-name>`
- Wait for IP:
  - `cakectl waitip <vm-name>`
- Open VNC display:
  - `cakectl vnc <vm-name>`

## Images and registry (`cakectl`)

- Image list/info/pull:
  - `cakectl image list <remote>`
  - `cakectl image info <image>`
  - `cakectl image pull <image>`
- Registry auth:
  - `cakectl login <host>`
  - `cakectl logout <host>`
- Push/pull VM images:
  - `cakectl pull <image> <name>`
  - `cakectl push <local-name> <remote-name>`

## Networks (`cakectl`)

- List networks:
  - `cakectl networks list`
- Inspect one network:
  - `cakectl networks infos <network>`
- Create/start/stop:
  - `cakectl networks create ...`
  - `cakectl networks start <network>`
  - `cakectl networks stop <network>`

## Compose (`cakectl compose`)

- Initialise a project:
  - `cakectl compose init`
- Start all services:
  - `cakectl compose up`
- Start specific services:
  - `cakectl compose up app database`
- Stop all services:
  - `cakectl compose down`
- List the projects and how many of their services run:
  - `cakectl compose ps`
- Show the status of a project's services (its `name:` in `compose.yml`):
  - `cakectl compose ps <name>`
- Remove and unregister (stop first):
  - `cakectl compose rm --stop`
- List all compose projects:
  - `cakectl compose ls`
- Use a custom file:
  - `cakectl compose up -f ./infra/staging.yml`

## `.cakerenv` environment (`cakectl init/up/down`)

- Create a `.cakerenv` template in the current directory:
  - `cakectl init`
- Create/start every VM in the file:
  - `cakectl up`
- Start only some VMs (their dependencies are not started):
  - `cakectl up app database`
- Stop every VM (reverse `depends-on` order):
  - `cakectl down`
- Use a custom file:
  - `cakectl up -f ./envs/dev.cakerenv`
- Format reference: [`.cakerenv` environments](cakerenv)

## Local daemon/admin (`caked`)

- Run daemon command directly:
  - `caked <command> ...`
- Certificates:
  - `caked certificates get`
  - `caked certificates generate`
- Service mode:
  - `caked service listen --disable-tls` *(enable traffic without TLS)*
  - `caked service listen --tcp`  *(enable listen on tcp)*
  - `caked service listen --rest` *(enable LXD REST API)*
  - `caked service listen --rest --web-ui /path/to/webui/dist` *(with web UI)*
  - `caked service status`
  - `caked service stop`
- Convert disk images:
  - `caked convert source.qcow2 destination.raw`
  - `caked convert --source-format vmdk source.vmdk destination.raw`

## Useful global options

- `cakectl --connect <address>`
- `cakectl --disable-tls`
- `cakectl --system`
- `caked --log-level <level>`
- `caked --json`

## Docs links

- Detailed command groups: [Command Summary](command-summary)
- Troubleshooting: [Troubleshooting](troubleshooting)

## Real workflows

### 1) Create and start a VM

from OCI registry

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm oci://ghcr.io/example/image:latest
```

from https

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img
```

from simplestream remote

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 demo-vm ubuntu:noble
```

choosing the root-disk format (`asif` is the default on macOS 26+, `raw` on older hosts — see [Disk formats](command-summary#disk-formats-raw-and-asif))

```bash
cakectl build --cpus 4 --memory 8192 --disk-size 40 --disk-format asif demo-vm ubuntu:noble
```

> ⚠️ In the App Store (sandboxed) version, resizing an **ASIF** disk with `configure --disk-size` is not available from the command line — use the Caker application or run the `diskutil image resize` command shown in the error message.

### 2) Start an existing VM, wait for IP, inspect status

```bash
cakectl start demo-vm
cakectl waitip demo-vm
cakectl infos demo-vm
```

### 3) Open shell and run one command in guest

```bash
cakectl shell demo-vm
cakectl exec demo-vm -- uname -a
```

### 4) Connect to VM display via VNC

```bash
cakectl start demo-vm
cakectl vnc demo-vm
```

### 5) Convert a QCOW2 or VMDK image to raw

```bash
# QCOW2 (default)
caked convert ubuntu-cloud.qcow2 ubuntu.raw

# VMDK
caked convert --source-format vmdk disk.vmdk disk.raw
```

### 6) Push a local VM image to remote registry

```bash
cakectl login ghcr.io --username <username> --password <password>
cakectl push demo-vm ghcr.io/<owner>/demo-vm:latest
cakectl logout ghcr.io
```

### 7) Create and manage a shared network

```bash
cakectl networks create --mode shared --gateway 192.168.105.1 --dhcp-end 192.168.105.254 --netmask 255.255.255.0 shared-dev
cakectl networks start shared-dev
cakectl networks infos shared-dev
cakectl networks stop shared-dev
```

### 8) Create a macOS VM from an IPSW (unattended Setup Assistant)

Apple Silicon only. Requires `--autoinstall` to trigger PackerLite. The macOS version is detected from the IPSW filename; otherwise pass `--macos-version` — see [PackerLite](command-summary#packerlite).

A file on this Mac (ISO, IPSW) is built with `caked build`: `cakectl` refuses local files. The unattended install logs in over SSH with the password, hence `--password` and `--clear-password`.

```bash
cakectl build my-macos-vm --user admin --password admin --clear-password --autoinstall \
  https://updates.cdn-apple.com/.../UniversalMac_26.6_25G72_Restore.ipsw
```

```bash
# non-standard filename: an explicit macOS version is required
caked build my-macos-vm --user admin --password admin --clear-password --autoinstall --macos-version macos26 "ipsw://$PWD/restore.ipsw"
```

### 9) Create a Linux VM from a non-Ubuntu ISO (unattended provisioning)

Requires `--autoinstall`. For Fedora, CentOS Stream, RHEL, openSUSE, or Debian, the template is auto-selected from the ISO filename — see [PackerLite](command-summary#packerlite).

```bash
caked build my-fedora-vm --user admin --password admin --clear-password --autoinstall \
  "iso://$PWD/Fedora-Workstation-Live-x86_64-42.iso"
```

For any other distro, `--template` is required:

```bash
caked build my-linux-vm --user admin --password admin --clear-password --autoinstall \
  --template ./my-distro.packerlite.yaml "iso://$PWD/my-distro.iso"
```

</div>

{% include lang-toggle.html %}
