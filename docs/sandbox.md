---
layout: default
title: Sandbox
nav_order: 11
---

<!-- markdownlint-disable MD033 MD024 -->

<div class="lang-fr" style="display:none" markdown="1">

# Sandbox (bac à sable)

Caker propose deux versions : une version en téléchargement direct, sans App Sandbox, et une version App Store qui s'exécute dans l'App Sandbox de macOS (entitlement `com.apple.security.app-sandbox`). La version sandboxée ne peut lire et écrire que dans un ensemble de répertoires précis, et Caker applique en plus ses propres restrictions pour deux fonctionnalités liées aux VM : les sockets Unix et les répertoires partagés Virtio-FS. Quelques autres fonctionnalités sont tout simplement indisponibles dans cette version, comme le serveur DHCP propre à caked (et avec lui le résolveur DNS de Compose en tant que serveur DNS principal du réseau). Cette page documente les deux familles de limitations.

## Vérifier si vous êtes en version sandboxée

```bash
cakectl sandbox                 # sandboxed: true / false
caked sandbox --json            # {"sandboxed": true}
```

`Bundle.isApplicationSandboxed` est la source de vérité unique utilisée dans tout le code ; elle est calculée une seule fois (puis mise en cache) à partir de la signature de code du binaire en cours d'exécution, en vérifiant la présence de l'entitlement `com.apple.security.app-sandbox`.

## Chemins des sockets Unix

Un socket Unix se lie via une structure `sockaddr_un`, dont le champ `sun_path` est limité par macOS à 104 octets, terminateur NUL compris. Caker se réserve une marge de 103 octets (`URL.maxSocketPathLength`) pour la cible complète `unix://<chemin>`.

Les répertoires de VM peuvent être assez imbriqués (`~/Library/.../vms/<dossier>.cakedvm/...`), si bien qu'un chemin de socket complet par VM (socket de l'agent, de la console, de contrôle réseau, du service `vmrun`) peut facilement dépasser cette marge dès que le répertoire personnel ou le nom du réseau est un peu long. Le cas échéant, `URL.socketPath(name:)` se rabat sur un chemin bien plus court :

- **Version sandboxée** : le chemin court est reconstruit directement sous le répertoire personnel du conteneur du sandbox, sous la forme `<dernier composant du chemin d'origine>.<name>` — sans sous-répertoire relatif au home, puisque seul le conteneur lui-même est garanti accessible en écriture.
- **Version non sandboxée** : le chemin court se rabat plutôt sur `NSTemporaryDirectory()`.

Le nom d'une VM ne pèse pas sur cette marge : le dossier d'une VM porte une courte empreinte de son nom (12 caractères hexadécimaux au plus), la correspondance étant conservée dans `$(caked home)/vmnames.json` et dans le `cake.json` de la VM. Un nom de VM peut donc compter jusqu'à 255 caractères (le nom d'hôte de l'invité est tronqué à 63). Les VM créées par une version précédente gardent le dossier qui porte leur nom. Les noms de réseau restent limités par la marge : `URL.maxNetworkNameLength` vaut `maxSocketPathLength` moins la longueur du chemin de votre répertoire personnel, moins les suffixes fixes ajoutés par Caker (`net`).

Par ailleurs, les sockets définis par l'utilisateur et attachés à une VM (`cakectl config vm --socket <url>`) subissent une vérification plus stricte : quand le processus en cours est sandboxé *et* que ce n'est pas le runner de VM intégré à Caker.app (`Bundle.fileAccessRestricted`), tout socket dont le chemin de liaison sort du répertoire personnel du conteneur du sandbox est abandonné — silencieusement, avec seulement un avertissement dans les logs (`.fileAccessRestricted is enabled, skipping socket: ...`) — plutôt que de faire échouer le démarrage de la VM. L'App Sandbox ne peut tout simplement pas créer un fichier de socket Unix à un chemin arbitraire du disque.

## Répertoires partagés et disques additionnels

Le partage de répertoire (`-v`/`--mount <source>[:<destination>][,ro][,name=][,uid=][,gid=]`, basé sur `VZSharedDirectory`/Virtio-FS) et l'attachement de disques additionnels (disques supplémentaires au-delà du disque de démarrage) passent par le même filtre : `Utilities.isValidSharePoint`.

Hors du sandbox, ou lorsque l'exécution a lieu dans le processus GUI de Caker.app lui-même, n'importe quel chemin est autorisé — l'application peut déjà y accéder, ou l'utilisateur l'a choisi via un panneau de fichiers qui accorde un bookmark à portée de sécurité. Dans la CLI/le démon sandboxé (`fileAccessRestricted == true`), seuls ces chemins sont acceptés :

- `~/Documents`, `~/Download`, `~/Public` — les répertoires d'exception du sandbox propres à macOS, toujours accessibles en lecture/écriture par n'importe quelle application sandboxée
- Tout chemin sous le répertoire personnel du conteneur du sandbox de l'application elle-même

Tout le reste — un volume externe, un chemin sous un répertoire de projet, ou un dossier relatif au home absent de cette liste — est silencieusement retiré de la configuration de la VM (là encore, un simple avertissement dans les logs), sans erreur bloquante. La VM démarre quand même ; elle se retrouve simplement sans ce montage ou ce disque.

Notez que cette liste d'autorisation est plus restreinte que les exceptions de lecture seule/lecture-écriture relatives au home déclarées dans les entitlements de l'application (`~/.ssh/`, `~/.tart/`, `~/.docker/`, répertoires de support d'UTM/VirtualBuddy, etc.) — celles-ci existent pour permettre à Caker d'*importer* des VM/clés depuis d'autres outils, elles n'étendent pas ce que vous pouvez passer à `--mount` ou attacher comme disque additionnel.

Dans l'interface graphique de Caker.app, le sélecteur de montage démarre par défaut sur `~/Public` en version sandboxée (au lieu de tout votre répertoire personnel), pour indiquer un dossier garanti fonctionnel.

## Fonctionnalités indisponibles

Au-delà des filtres de chemins ci-dessus, certaines fonctionnalités ne peuvent pas fonctionner dans l'App Sandbox. Caker.app les rappelle au premier lancement de la version App Store, dans la fenêtre « Exécution dans l'App Sandbox » :

- **Résolveur DNS de Compose** — joindre une VM par son nom : `<service>.<projet>.compose.internal` pour un service compose, `<nomvm>.compose.internal` pour n'importe quelle VM (par exemple `mariadb.myapp.compose.internal`). La version sandboxée ne peut pas faire tourner le serveur DHCP par réseau de caked (il exige root et `/dev/bpf`) : ses réseaux gardent le DHCP de vmnet, qui ne sait pas annoncer le port du résolveur. Le résolveur écoute sur le port non privilégié 28053 et les invités y sont dirigés de l'intérieur (un fichier `systemd-resolved`, ou `dnsmasq` sous Alpine, écrit par le script d'installation de l'agent). Cette configuration n'a **pas été vérifiée dans la sandbox**, et elle n'existe que pour les invités construits après son installation. Contournement : joindre les VM par leur adresse IP (`cakectl infos <vm>`), ou utiliser la version en téléchargement direct sous macOS 26+, où le DHCP distribue le résolveur et transmet les autres noms en amont (sous macOS 15, ou avec `CAKED_VMNET_DHCP=vmnet`, cette version garde aussi le DHCP de vmnet et n'aide pas). Voir [Compose](compose) (« Résolution DNS entre services »).
- **Joindre IMDS à l'adresse `169.254.169.254`** de style AWS — la sandbox bloque la redirection `pf` d'alias d'adresse dont elle a besoin. IMDS lui-même reste joignable à l'adresse de la passerelle, sur son port non privilégié. Voir [IMDS](imds).
- **Redimensionner un disque ASIF** et **attacher des périphériques de bloc physiques** depuis la ligne de commande. Voir [Dépannage](troubleshooting) et la [FAQ](faq).
- **Les invités Windows 11** (`--autoinstall` sur une ISO Windows) : ni installation ni lancement. L'installateur lance `hdiutil`, `diskutil` et `rsync` pour préparer le support d'installation, ce que le bac à sable n'autorise pas, et la version App Store ne lance pas les VM Windows. L'assistant de création refuse une ISO Windows dans cette version, `build --autoinstall` répond « L'installation de Windows n'est pas disponible dans la version App Store » et une VM Windows déjà installée avec l'autre version ne démarre pas non plus. Contournement : utiliser la version en téléchargement direct. Voir [Provisioning](provisioning) et la [FAQ](faq).

Le déplacement du répertoire cake home n'est pas proposé non plus : la version sandboxée garde toujours ses données dans son conteneur App Group. La commande `caked relocate` n'existe pas dans cette version, et l'onglet Avancé des réglages de Caker.app n'a pas de section Stockage. Voir [Résumé des commandes](command-summary).

La version en téléchargement direct n'a aucune de ces limitations.

## Voir aussi

- [Résumé des commandes](command-summary) — référence complète des options `--mount`, `--socket`, `--disk`
- [Dépannage](troubleshooting) — redimensionnement de disque ASIF et autres échecs propres au sandbox
- [FAQ](faq) — différences fonctionnelles entre version sandboxée et version en téléchargement direct

</div>

<div class="lang-en" style="display:block" markdown="1">

# Sandbox

Caker ships two builds: a direct-download build with no App Sandbox, and an App Store build that runs inside the macOS App Sandbox (`com.apple.security.app-sandbox`). The sandboxed build can only read and write a fixed set of locations, and Caker enforces additional restrictions of its own on top of that for two VM-facing features: Unix domain sockets and Virtio-FS shared directories. A few other features are simply unavailable in this build, such as caked's own DHCP server (and with it the Compose DNS resolver as the network's main DNS server). This page documents both kinds of limitation.

## Checking whether you're sandboxed

```bash
cakectl sandbox                 # sandboxed: true / false
caked sandbox --json            # {"sandboxed": true}
```

`Bundle.isApplicationSandboxed` is the single source of truth used throughout the codebase; it's derived once (and cached) from the running binary's code signature, by checking for the `com.apple.security.app-sandbox` entitlement.

## Unix domain socket paths

Unix domain sockets are bound through a `sockaddr_un` struct, whose `sun_path` field macOS limits to 104 bytes including the NUL terminator. Caker uses a 103-byte budget (`URL.maxSocketPathLength`) for the full `unix://<path>` target.

VM directories can nest fairly deep (`~/Library/.../vms/<folder>.cakedvm/...`), so a fully-qualified per-VM socket path (agent socket, console socket, network control socket, VM-run service socket) can easily exceed that budget once you factor in a long home directory or network name. When it does, `URL.socketPath(name:)` falls back to a much shorter path:

- **Sandboxed build**: the short path is rebuilt directly under the sandbox container's home directory, as `<original last path component>.<name>` — no home-relative subdirectories, since only the container itself is guaranteed writable.
- **Non-sandboxed build**: the short path falls back to `NSTemporaryDirectory()` instead.

A VM's name doesn't weigh on this budget: a VM's folder carries a short digest of its name (12 hexadecimal characters at most), and the correspondence is kept in `$(caked home)/vmnames.json` and in the VM's `cake.json`. A VM name can therefore have up to 255 characters (the guest's host name is cut to 63). VMs created by an earlier version keep the folder that has their name. Network names are still limited by the budget: `URL.maxNetworkNameLength` is `maxSocketPathLength` minus your home directory path length minus the fixed suffixes Caker appends (`net`).

Separately, user-defined sockets attached to a VM (`cakectl config vm --socket <url>`) are subject to a stricter check: when the running process is sandboxed *and* not the embedded Caker.app VM runner (`Bundle.fileAccessRestricted`), any socket whose bind path resolves outside your sandbox container's home directory is dropped — silently, with only a warning logged (`.fileAccessRestricted is enabled, skipping socket: ...`) — rather than failing the VM start. The App Sandbox simply cannot create a Unix socket file at an arbitrary path on disk.

## Shared directories and additional disks

Directory sharing (`-v`/`--mount <source>[:<destination>][,ro][,name=][,uid=][,gid=]`, backed by `VZSharedDirectory`/Virtio-FS) and additional disk attachments (extra disk images beyond the boot disk) go through the same gate: `Utilities.isValidSharePoint`.

Outside the sandbox, or when running inside Caker.app's own GUI process, any path is allowed — the app can already read it, or the user picked it through a file panel that grants a security-scoped bookmark. In the sandboxed CLI/daemon (`fileAccessRestricted == true`), only these are accepted:

- `~/Documents`, `~/Download`, `~/Public` — macOS's own sandbox-exception folders, always readable/writable by any sandboxed app
- Any path under the app's own sandbox container home directory

Anything else — an external volume, a path under a project directory, or a home-relative folder not in that list — is silently dropped from the VM configuration (again just a warning log), not rejected with an error. The VM still starts; it simply comes up without that mount or disk.

Note that this allow-list is narrower than the read-only/read-write home-relative exceptions declared in the app's entitlements (`~/.ssh/`, `~/.tart/`, `~/.docker/`, UTM/VirtualBuddy support directories, etc.) — those exist to let Caker *import* VMs/keys from other tools, they don't extend what you can pass to `--mount` or attach as an extra disk.

In the Caker.app GUI, the mount picker defaults to browsing `~/Public` when sandboxed (instead of your full home directory) as a hint toward a folder that's guaranteed to work.

## Features that are unavailable

Beyond the path filters above, some features cannot work inside the App Sandbox. Caker.app reminds you of them the first time the App Store build launches, in the "Running in the App Sandbox" window:

- **Compose DNS resolver** — reaching a VM by name: `<service>.<project>.compose.internal` for a compose service, `<vmname>.compose.internal` for any VM (for example `mariadb.myapp.compose.internal`). The sandboxed build can't run caked's own per-network DHCP server (it needs root and `/dev/bpf`), so its networks keep vmnet's DHCP, which cannot advertise the resolver's port. The resolver listens on the unprivileged port 28053 and the guests are pointed at it from the inside (a `systemd-resolved` drop-in, or `dnsmasq` on Alpine, written by the agent install script). That setup has **not been verified inside the sandbox**, and it only exists for guests built after it was installed. Workaround: reach VMs by IP address (`cakectl infos <vm>`), or use the direct-download build on macOS 26+, where DHCP hands out the resolver and forwards other names upstream (on macOS 15, or with `CAKED_VMNET_DHCP=vmnet`, that build keeps vmnet's DHCP as well and does not help). See [Compose](compose) ("DNS resolution between services").
- **Reaching IMDS at the AWS-style `169.254.169.254` address** — the sandbox blocks the `pf` address-alias redirect it needs. IMDS itself is still reachable at the gateway address, on its unprivileged port. See [IMDS](imds).
- **Resizing an ASIF disk** and **attaching physical block devices** from the command line. See [Troubleshooting](troubleshooting) and the [FAQ](faq).
- **Windows 11 guests** (`--autoinstall` on a Windows ISO): neither installing nor running them. The installer runs `hdiutil`, `diskutil` and `rsync` to prepare the installation media, which the sandbox does not allow, and the App Store build does not run Windows VMs. The creation wizard refuses a Windows ISO in this build, `build --autoinstall` answers "Windows installation is not available in the App Store build", and a Windows VM installed with the other build does not start either. Workaround: use the direct-download build. See [Provisioning](provisioning) and the [FAQ](faq).

Relocating the cake home directory isn't offered either: the sandboxed build always keeps its data in its App Group container. The `caked relocate` command doesn't exist in this build, and the Advanced tab of Caker.app's settings has no Storage section. See [Command Summary](command-summary).

The direct-download build has none of these limitations.

## See also

- [Command Summary](command-summary) — full `--mount`, `--socket`, `--disk` flag reference
- [Troubleshooting](troubleshooting) — ASIF disk resize and other sandbox-only failures
- [FAQ](faq) — sandboxed vs. direct-download build feature differences

</div>

{% include lang-toggle.html %}
