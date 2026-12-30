---
layout: default
title: Compose
nav_order: 10
---

<!-- markdownlint-disable MD033 MD024 -->

<div class="lang-fr" style="display:none" markdown="1">

# Compose

Caker compose vous permet de définir et gérer des environnements multi-VM à partir d'un fichier `compose.yml`, dans un format compatible avec Docker Compose.

Pour une ou deux VM de développement liées à un dépôt, le format plus léger [`.cakerenv`](cakerenv) (`cakectl init/up/down`) peut suffire — voir la [comparaison des deux formats](cakerenv#choisir-entre-cakerenv-et-compose).

## Démarrage rapide

```bash
# Générer un modèle compose.yml dans le répertoire courant
cakectl compose init

# Éditer compose.yml, puis démarrer tous les services
cakectl compose up

# Vérifier le statut
cakectl compose ps

# Arrêter tous les services
cakectl compose down

# Supprimer toutes les VM de service
cakectl compose rm --stop
```

Le modèle généré par `compose init` est un exemple complet à deux VM (MariaDB + phpMyAdmin, compatible arm64/amd64), embarqué dans Caker sous forme de fichier `compose-template.yml` — MariaDB y crée un compte dédié `MYSQL_USER`/`MYSQL_PASSWORD` pour se connecter à phpMyAdmin, et phpMyAdmin accepte n'importe quel serveur ou celui indiqué par `PMA_HOST` — voir « Paquets », « Fichiers additionnels » et « Commandes post-installation » ci-dessous pour le détail de son installation via `packages`/`write_files`/`post_commands`.

## Ordre de recherche du fichier

Lorsque `-f` n'est pas spécifié, Caker recherche un fichier compose dans le répertoire courant dans cet ordre :

1. `compose.yml`
2. `compose.yaml`
3. `docker-compose.yml`
4. `docker-compose.yaml`

## Format de compose.yml

```yaml
name: myproject          # nom du projet — également utilisé comme préfixe du nom de VM
autostart: true          # extension Caker : les VM du projet démarrent avec caked (défaut true)

services:
  app:
    image: ubuntu:26.04  # image cloud ; même syntaxe que cakectl build (ou `alias:<id>`, voir ci-dessous)
    ports:
      - "3000:3000"      # host:container[/proto] — TCP par défaut
      - "8080:80/tcp"
    sockets:             # extension Caker : redirection de socket unix
      - "/tmp/docker.sock:/var/run/docker.sock"
      - "/tmp/host.sock:/tmp/guest.sock/udp"
    volumes:
      - ".:/workspace"   # montage virtio-FS host:guest
    environment:         # injecté dans /etc/environment via cloud-init
      - NODE_ENV=production
      - DEBUG=1
    networks:
      - default          # réseau nommé défini dans la section networks:
    depends_on:
      - database         # démarrer database avant app (liste ou map de conditions)
    deploy:
      resources:
        limits:
          cpus: "2"      # nombre de vCPU
          memory: 2048M  # RAM : M/MB, G/GB
    hostname: app-host   # nom d'hôte invité
    restart: "no"        # accepté mais informatif seulement (VM, pas conteneurs)

    # Extensions VM Caker (ne font pas partie de la spec Docker Compose) :
    disk: 20             # taille du disque racine en Gio (défaut 10)
    user: ubuntu         # nom d'utilisateur invité pour exec/sh
    password: ubuntu     # mot de passe invité
    nested: false         # activer la virtualisation imbriquée
    autostart: false      # ne pas démarrer cette VM avec caked (l'emporte sur `autostart` à la racine)
    disk_format: raw      # format du disque (défaut : format par défaut de Caker)
    ifnames: true         # noms d'interfaces réseau prévisibles (défaut true)
    dynamic_port_forwarding: false  # redirection de ports dynamique (défaut false)
    ssh_authorized_key: ~/.ssh/id_ed25519.pub  # clé publique SSH, ou chemin d'un fichier qui la contient
    packages:             # paquets apt/dnf/apk/zypper installés via cloud-init à la construction
      - git
      - curl
    write_files:          # fichiers supplémentaires écrits dans l'invité via cloud-init
      - path: /etc/myapp/app.conf
        content: "key = value"   # texte inline …
      - path: /etc/myapp/from-host.conf
        source: ./app.conf       # … ou un fichier lu sur l'hôte (résolu comme `volumes:`)
    post_commands:        # exécutées après packages/write_files via cloud-init
      - systemctl enable --now docker

  database:
    image: ubuntu:26.04
    environment:
      POSTGRES_PASSWORD: secret
    networks:
      - default
    deploy:
      resources:
        limits:
          cpus: "2"
          memory: 4096M
    disk: 40
    user: ubuntu
    password: ubuntu

networks:
  default:
    driver: bridge       # attache la VM à un réseau physique/bridgé — voir "Réseaux" ci-dessous
```

### Image d'un service (`image`)

`image:` accepte les mêmes références que `cakectl build` (`ubuntu:26.04`, une URL d'image cloud). Préfixée par `alias:`, elle désigne un identifiant du catalogue `VMImages.json` (`cakectl aliases` les liste), comme `cakectl build --alias` : `image: alias:alpine324`. Un identifiant inconnu fait échouer `compose up` avant la création de la première VM ; le CPU et la mémoire sont relevés au minimum de l'entrée du catalogue, sans jamais baisser une valeur plus haute.

### Nommage des VM

Chaque service est provisionné en tant que VM nommée `compose-<projectName>-<serviceName>`. Par exemple, un projet nommé `myproject` avec un service nommé `app` crée une VM appelée `compose-myproject-app`. Vous pouvez l'inspecter avec `cakectl infos compose-myproject-app`.

### depends_on

Les formes courte et longue sont toutes deux prises en charge :

```yaml
# Forme courte
depends_on:
  - database

# Forme longue (la condition est acceptée mais non appliquée — Caker démarre dans l'ordre quoi qu'il en soit)
depends_on:
  database:
    condition: service_healthy
```

### Syntaxe de la mémoire

`deploy.resources.limits.memory` accepte :

| Valeur | Signification |
| --- | --- |
| `2048M` / `2048MB` | 2048 Mio |
| `2G` / `2GB` | 2048 Mio |
| `2048` | 2048 Mio (entier brut) |

### Ports et volumes

`ports:` accepte `hôte:invité[/tcp|udp|both]` (ou un port seul, utilisé des deux côtés) ; tout le reste — une adresse hôte (`127.0.0.1:8080:80`, `host_ip:` en forme longue), une plage de ports, un protocole inconnu — est refusé avec une erreur plutôt que transformé en silence en une redirection différente. Les entrées de `sockets:` illisibles sont refusées de la même façon ; le répertoire de l'hôte d'un socket (par exemple `~/.docker/run`) est créé s'il n'existe pas.

`volumes:` accepte `hôte:invité` ; le `:ro` de Docker (ou `read_only: true` en forme longue) rend le partage en lecture seule.

### Réseaux

`driver: bridge` attache toujours la VM à un **réseau physique/bridgé réel** — au sens d'Apple Virtualization.framework, pas au sens Docker (qui désigne un simple commutateur virtuel privé, hébergé sur l'hôte). Caker n'a pas d'équivalent au « bridge » de Docker : il n'y a donc rien à *créer*, seulement une interface existante à référencer.

La résolution du nom cible fonctionne ainsi :

- Si le réseau déclare un champ `name:`, celui-ci l'emporte — utilisé notamment avec `external: true`, pour désigner une interface déjà existante.
- Sinon, la **clé** du réseau elle-même sert directement d'identifiant d'interface physique (par ex. `en0`) — Caker vérifie qu'une telle interface existe réellement sur l'hôte et échoue immédiatement sinon (`compose up` renvoie une erreur claire plutôt que de démarrer la VM sans réseau).
- Exception : la clé réservée **`default`** (la convention Docker Compose de réseau implicite — c'est celle du modèle généré par `compose init`) se résout vers l'interface bridgée par défaut configurée dans Caker (réglable dans `caker` → Réglages avancés → « Bridged network ») — il n'y a pas moyen de deviner quelle carte réseau hôte un réseau `default` nu devrait utiliser. Un `default` non déclaré (aucune entrée `networks:` de premier niveau, ou un `default:` vide) se résout de la même façon, comme le réseau implicite de Docker Compose.

Lorsque `external: true`, Caker attache simplement la VM de service à l'interface déjà existante, sans validation supplémentaire.

### Paquets (`packages`)

Une extension VM Caker : liste de paquets (`apt`/`dnf`/`apk`/`zypper` selon la distribution de l'image) installés via cloud-init dès le premier démarrage de la VM, avant que `compose up` ne la considère comme prête. Dès que `packages:` est renseigné, Caker met par défaut à jour l'index des paquets au préalable (voir `package_update` ci-dessous pour le désactiver) — sans quoi l'installation peut échouer sur un index périmé ou vide dans une image fraîchement créée.

```yaml
packages:
  - git
  - curl
```

`package_update` (autre extension VM Caker) contrôle la mise à jour de l'index des paquets avant l'installation. Par défaut, elle est activée automatiquement dès que `packages:` ou `package_upgrade:` est renseigné ; une valeur explicite l'emporte toujours, dans les deux sens :

- `package_update: true` force la mise à jour même sans `packages:` — utile pour un service qui installe tout depuis `post_commands:` (comme `phpmyadmin` dans le modèle généré par `compose init`), qui sinon partirait d'un index périmé.
- `package_update: false` désactive la mise à jour implicite (miroir local pré-rempli, ou image de base dont l'index est déjà à jour et pour laquelle l'aller-retour ne fait que ralentir la construction).

```yaml
package_update: true
```

`package_upgrade: true` (autre extension VM Caker, indépendante de `packages:`) met à niveau **tous** les paquets déjà installés sur l'image, pas seulement ceux listés — contrairement à la mise à jour de l'index, ceci n'est jamais activé automatiquement : une mise à niveau complète a un coût réel (construction plus lente, image moins reproductible), c'est donc à activer explicitement.

```yaml
package_upgrade: true
```

### Fichiers additionnels (`write_files`)

Une autre extension VM Caker : liste de fichiers écrits dans l'invité via cloud-init au premier démarrage. Chaque entrée précise `path:` et exactement l'un de `content:` (texte inline) ou `source:` (un chemin lu sur l'**hôte**, résolu de la même façon que le côté hôte de `volumes:` — relatif au répertoire courant) ; `permissions:`, `owner:` et `append:` sont optionnels.

```yaml
write_files:
  - path: /etc/myapp/app.conf
    content: "key = value"
    permissions: "0644"
  - path: /etc/myapp/from-host.conf
    source: ./app.conf
    append: true
```

Un fichier `source:` qui n'est pas du texte UTF-8 valide est encodé en base64 automatiquement (`encoding: b64`), plutôt que de faire échouer la construction — un petit fichier binaire fonctionne donc aussi.

### Commandes post-installation (`post_commands`)

Une autre extension VM Caker : liste de commandes shell exécutées via cloud-init **après** l'installation des paquets et l'écriture des fichiers (`runcmd` de cloud-init s'exécute toujours dans la dernière étape du démarrage, quel que soit l'ordre des sections dans le fichier).

```yaml
post_commands:
  - systemctl enable --now docker
  - usermod -aG docker ubuntu
```

`packages`, `write_files`, `post_commands` et `environment` partagent le même document cloud-init `user-data` — tous sont combinés en un seul fichier lors de la construction (y compris le fichier `/etc/environment` généré par `environment`, fusionné dans la même clé `write_files:` que vos propres entrées), vous pouvez donc les utiliser ensemble sans conflit.

### Démarrage automatique (`autostart`)

Les VM créées par compose démarrent avec `caked`. Le champ `autostart: false` à la racine du fichier le désactive pour tout le projet ; le champ `autostart` d'un service l'emporte sur celui de la racine.

Le réglage est appliqué à la construction de la VM : une VM existante le garde, on le change avec `cakectl configure <vm> --autostart false`. `compose down` ne le modifie pas : une VM dont le démarrage automatique est activé redémarre au prochain lancement de `caked`.

### Autres extensions VM

Quelques extensions VM Caker supplémentaires, toutes facultatives :

- `disk_format` — format du disque de la VM (`raw`, etc.) ; par défaut, le format par défaut de Caker.
- `ifnames` — noms d'interfaces réseau prévisibles dans l'invité ; `true` par défaut.
- `dynamic_port_forwarding` — active la redirection de ports dynamique ; `false` par défaut.
- `ssh_password_auth` — autorise l'authentification SSH par mot de passe pour le compte de l'invité (`ssh_pwauth` de cloud-init) ; `false` par défaut, auquel cas seule une clé SSH permet de se connecter.
- `ssh_authorized_key` — une clé publique SSH (`ssh-ed25519 AAAA…`) **ou le chemin d'un fichier** qui la contient (`~` est développé). Un chemin est lu et nettoyé dès le chargement du fichier : un fichier introuvable fait échouer `compose up` immédiatement, avant qu'aucune VM de la stack ne soit construite.

Quand `user`/`password` sont omis, l'invité est créé avec `admin`/`admin`.

## Sous-commandes

> Si `caked` s'exécute en tant que service, utilisez `cakectl compose`. Si vous exécutez `caked` directement (sans service), utilisez `caked compose`.

### `compose up`

Crée les VM qui manquent, puis démarre les services dans l'ordre de `depends_on` : aucune VM n'est démarrée tant qu'elles ne sont pas toutes construites.

Un service n'est démarré qu'une fois **cloud-init terminé** dans la VM du précédent (et pas seulement son IP connue) : ses `packages` et `post_commands` ont alors été exécutés, sauf dans les cas ci-dessous. `up` attend aussi la fin du dernier.

- Si cloud-init se termine avec des erreurs, une partie de ce travail a pu échouer : `up` continue et le signale dans son message (voir `/var/log/cloud-init-output.log` dans la VM).
- Si cloud-init tourne encore après 30 minutes, si la VM s'arrête, ou si l'agent d'une VM nouvellement construite ne répond pas pendant la durée de `--wait-ip-timeout`, `up` échoue et les services suivants ne sont pas démarrés.
- Pour une VM qui existait déjà et dont l'agent ne répond pas, la fin de cloud-init reste inconnue : `up` le signale et continue.
- Les VM sans cloud-init (macOS, Windows, ISO installée à la main) ne sont pas attendues.

```
cakectl compose up [-f <file> | -n <name>] [--wait-ip-timeout <seconds>] [services...]
caked    compose up [-f <file> | -n <name>] [--wait-ip-timeout <seconds>] [services...]
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-f, --file <path>` | détection auto | Chemin du fichier compose |
| `-n, --name <name>` | — | Nom d'un projet déjà enregistré (voir `compose ls`) ; utilisé à la place du fichier |
| `--wait-ip-timeout <seconds>` | `180` | Durée d'attente de l'IP de chaque VM avant abandon |
| `[services...]` | tous | Limiter à des services nommés spécifiques |

Si une construction échoue, rien n'est démarré. Si `up` échoue (construction ou démarrage), les VM déjà construites sont enregistrées : relancer `compose up` les démarre sans les recréer, et construit celles qui manquent.

Avec `-n/--name`, `up` ne lit aucun fichier : il démarre le projet déjà enregistré tel qu'il est (sa définition enregistrée n'est pas modifiée). C'est ce que font les actions **Démarrer** de la barre latérale et de la barre de menus de Caker.app (sans service `caked`, l'application exécute pour cela le `caked compose up -n <name>` qu'elle embarque). Il faut que le projet figure dans `compose ls`, sinon `up` échoue avec `compose <name> not found`.

Le fichier lu par `up` remplace la définition enregistrée pour ce projet, donc un service **ajouté** au fichier depuis le dernier `up` est construit et démarré. Une VM déjà construite, elle, n'est jamais reconstruite : son matériel, son disque, son réseau et sa configuration cloud-init sont fixés à la création. Si la définition d'un tel service a changé, `up` se contente de le démarrer et l'indique dans son message — pour appliquer le changement, supprimez-le (`compose rm`) puis relancez `compose up`. De même, un service **retiré** du fichier garde sa VM (qui n'est plus atteinte par `down`/`rm`/`ps`, puisqu'ils parcourent la définition courante) et `up` le signale.

Un seul `up` à la fois par projet : tant qu'il tourne, un second est refusé (`« <projet> » est déjà en cours de démarrage`).

#### Annuler un `up`

Un `up` en cours peut être annulé. Il défait alors ce qu'il a fait :

- les VM qu'il a **créées** sont arrêtées et **supprimées** ;
- les VM qui existaient déjà et qu'il a **démarrées** sont arrêtées de force (comme `stop --force`), et conservées ;
- les VM qui tournaient déjà avant lui restent en marche.

Le registre des projets revient à son état précédent (un nouveau projet n'est pas enregistré). Si une VM ne peut pas être arrêtée ou supprimée, elle reste dans le projet et le message le dit : `compose rm --stop` la retire. L'annulation prend effet tout de suite pendant une construction ou le démarrage d'une VM créée par ce `up` ; pendant le démarrage d'une VM existante, elle attend qu'il se termine pour arrêter la VM. L'arrêt forcé équivaut à couper le courant : ce que la VM n'avait pas encore écrit sur son disque est perdu.

Pour annuler :

- `cakectl compose up` et `caked compose up` : `Ctrl-C` (un second `Ctrl-C` quitte sans attendre la fin de l'annulation) ;
- avec un service `caked` : l'`up` figure dans les tâches (`compose up <projet>`), à annuler avec `cakectl tasks cancel <id>` ou dans la catégorie **Tâches** de Caker.app ;
- dans Caker.app : le bouton **Annuler** de l'éditeur Compose, ou celui affiché avec la progression dans la liste et le panneau de détail.

Perdre la connexion au service (fermer Caker.app, couper le réseau) n'annule **pas** un `up` mené par `caked`.

### `compose down`

Arrête les services dans l'ordre inverse de `depends_on`.

```
cakectl compose down [-f <file> | -n <name>] [--force] [services...]
caked    compose down [-f <file> | -n <name>] [--force] [services...]
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-f, --file <path>` | détection auto | Chemin du fichier compose |
| `-n, --name <name>` | — | Nom d'un projet déjà enregistré (voir `compose ls`) ; utilisé à la place du fichier |
| `--force` | désactivé | Forcer l'arrêt sans arrêt gracieux |
| `[services...]` | tous | Limiter à des services nommés spécifiques |

### `compose ps`

Affiche le statut des services enregistrés sous ce projet compose.

La sortie liste les services (nom, image, statut) ; si le projet n'est pas enregistré ou si l'appel échoue, elle affiche la raison de l'échec.

```
cakectl compose ps [-f <file> | -n <name>] [services...]
caked    compose ps [-f <file> | -n <name>] [services...]
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-f, --file <path>` | détection auto | Chemin du fichier compose |
| `-n, --name <name>` | — | Nom d'un projet déjà enregistré (voir `compose ls`) ; utilisé à la place du fichier |
| `[services...]` | tous | Limiter à des services nommés spécifiques |

### `compose rm`

Supprime les VM de service et désenregistre le projet.

```
cakectl compose rm [-f <file> | -n <name>] [--stop] [--force] [services...]
caked    compose rm [-f <file> | -n <name>] [--stop] [--force] [services...]
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-f, --file <path>` | détection auto | Chemin du fichier compose |
| `-n, --name <name>` | — | Nom d'un projet déjà enregistré (voir `compose ls`) ; utilisé à la place du fichier |
| `--stop` | désactivé | Arrêter les services en cours avant suppression |
| `--force` | désactivé | Forcer l'arrêt sans arrêt gracieux (n'a d'effet qu'avec `--stop`) |
| `[services...]` | tous | Limiter à des services nommés spécifiques |

### `compose ls`

Liste tous les projets compose enregistrés et le statut de leurs services.

```
cakectl compose ls
```

Cette commande ne nécessite pas de fichier compose — elle lit le registre global des projets.

### `compose edit`

Reconstruit la définition d'un projet enregistré à partir du registre (`compose.json`), l'ouvre dans `$VISUAL`/`$EDITOR` (`vi` par défaut) et, si elle a changé, l'applique avec `compose up` (la définition éditée remplace celle enregistrée). Le registre ne conserve pas le `compose.yml` d'origine : les commentaires et la mise en forme ne sont pas restaurés.

```
cakectl compose edit [-o <path>] [--wait-ip-timeout <seconds>] <name>
caked    compose edit [-o <path>] [--wait-ip-timeout <seconds>] <name>
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-o, --output <path>` | aucun | Écrire la définition dans ce fichier au lieu de l'éditer (rien n'est appliqué) |
| `--wait-ip-timeout <seconds>` | 180 | Délai maximal d'attente de l'IP |
| `<name>` | requis | Nom du projet enregistré |

Le nom du projet ne peut pas changer. Si l'édition est invalide, le message d'erreur indique le fichier temporaire où elle a été conservée. `cakectl compose edit` demande à un `caked` qui renvoie la définition enregistrée ; avec un `caked` plus ancien, la commande échoue plutôt que d'appliquer une reconstruction partielle.

### `compose init`

Écrit un modèle `compose.yml` commenté dans le répertoire courant.

```
cakectl compose init [--force]
caked    compose init [--force]
```

| Option | Défaut | Description |
| --- | --- | --- |
| `-f, --force` | désactivé | Écraser un `compose.yml` existant |

### `compose library`

Bibliothèque de modèles `compose.yml` pour ce que les développeurs installent le plus souvent. Chaque modèle est un fichier `.yml` simple à lire et à modifier. La bibliothèque est fournie avec Caker (dossier `compose-library`, comme `VMImages.json` pour les images) et `library sync` la met à jour depuis la branche `main` du dépôt GitHub dans `<CAKE_HOME>/compose-library/`, qui prend alors le pas sur la copie fournie ; les fichiers de ce dossier peuvent être modifiés à la main (le prochain `sync` écrase ceux qu'il télécharge, et laisse ceux que vous avez ajoutés). Tant que les modèles ne sont pas publiés sur `main`, la synchronisation le signale et la copie fournie reste utilisée.

Ces commandes travaillent sur la machine où elles sont tapées et ne passent pas par `caked` : `clone` écrit le `compose.yml` dans votre répertoire, là où `compose up` le lit.

```
cakectl compose library [list] [-c catégorie] [mots…] [--format text|json]
cakectl compose library show <id> [--format text|json]
cakectl compose library clone <id> [-n nom] [-o chemin] [-f]
cakectl compose library sync [--format text|json]
cakectl compose library libraries [--format text|json]
cakectl compose library create <bibliothèque>
cakectl compose library delete <bibliothèque> [-f]
cakectl compose library add <bibliothèque> [fichier] [--from <id> [--from-library <bibliothèque>]] [--id …] [--name …] [-c …] [--summary …] [--tags …] [-f]
cakectl compose library edit <bibliothèque> <id> [--file chemin] [--id …] [--name …] [-c …] [--summary …] [--tags …]
cakectl compose library remove <bibliothèque> <id>
caked   compose library …                       # mêmes sous-commandes
```

| Sous-commande | Description |
| --- | --- |
| `list` | Liste les modèles ; `-c` filtre par catégorie, les mots filtrent sur l'id, le nom, le résumé, la catégorie et les étiquettes |
| `show <id>` | Affiche le `compose.yml` d'un modèle, pour le lire avant de le cloner |
| `clone <id>` | Écrit le modèle en `compose.yml` dans le répertoire courant (`-o` : fichier ou répertoire ; `-f` : écraser). `-n` renomme le projet, y compris les noms DNS compose que les services utilisent pour se trouver (`db.lamp.compose.internal`) |
| `sync` (alias `update`) | Met à jour la bibliothèque depuis GitHub. Une bibliothèque téléchargée n'est installée que si chaque modèle est valide |
| `libraries` | Liste vos bibliothèques personnelles et le nombre de modèles de chacune |
| `create <bibliothèque>` | Crée une bibliothèque personnelle vide (lettres minuscules, chiffres et tirets) |
| `delete <bibliothèque>` | Supprime une bibliothèque personnelle ; si elle contient encore des modèles, `-f` est nécessaire et les supprime avec elle |
| `add <bibliothèque> [fichier]` | Ajoute un fichier compose (par défaut le `compose.yml` du répertoire courant) à une bibliothèque, ou copie un modèle d'une autre bibliothèque avec `--from`. L'id vaut par défaut le nom du projet, la catégorie `Custom` ; `--id`, `--name`, `-c`, `--summary` et `--tags` (séparées par des virgules) les fixent. `-f` remplace un modèle de même id |
| `edit <bibliothèque> <id>` | Sans option, ouvre le fichier du modèle (ses lignes `# library-*` et son texte compose) dans `$VISUAL`/`$EDITOR` et l'enregistre s'il a changé. `--file` remplace le texte compose, les options de métadonnées changent les métadonnées (changer `--id` renomme le fichier) |
| `remove <bibliothèque> <id>` (alias `rm`) | Supprime un modèle d'une bibliothèque personnelle |

`list`, `show` et `clone` prennent `-l, --library <bibliothèque>` pour lire une bibliothèque personnelle, et `list --all` liste la bibliothèque fournie et toutes les vôtres (avec une colonne `LIBRARY`). Sans `--library`, `show` et `clone` cherchent d'abord dans la bibliothèque fournie, puis dans la seule bibliothèque personnelle qui contient cet id (plusieurs : `--library` est demandé).

Une bibliothèque personnelle est un dossier `<CAKE_HOME>/compose-libraries/<bibliothèque>/` de fichiers `<id>.yml` au même format que la bibliothèque fournie (lignes `# library-id`, `name`, `category`, `summary`, `tags`, une ligne vide, puis le texte compose) ; `sync` n'y touche jamais. Un fichier modifié à la main est lu aussi ; s'il n'est plus valide, il est ignoré et signalé.

Modèles fournis :

| Id | Catégorie | Contenu |
| --- | --- | --- |
| `docker-host` | Containers | An Ubuntu VM running the Docker engine and the compose plugin, with the default user in the docker group; ports 8080 and 8443 and the Docker socket are forwarded to the host. |
| `k3s` | Containers | A single-node k3s cluster; the Kubernetes API is forwarded to the host on port 6443, and the ingress (Traefik) on 8080 and 8443. |
| `mariadb-phpmyadmin` | Database | A MariaDB server and a phpMyAdmin web UI on a second VM that finds it through compose DNS. |
| `postgres` | Database | PostgreSQL from the Ubuntu archive, listening on every interface with an application role and database. |
| `redis` | Database | Redis from the Ubuntu archive, reachable from the host and from the other VMs, protected by a password. |
| `ubuntu-dev` | Development | A single Ubuntu 26.04 VM with the usual build tools, Git and Python ready to use; ports 3000 and 8000 are forwarded to the host for dev servers. |
| `gitea` | Development | A self-hosted Git forge (Gitea with SQLite and its built-in SSH server); the web UI is forwarded on 3000 and Git over SSH on 2222. |
| `rabbitmq` | Messaging | RabbitMQ with the management UI; AMQP is forwarded on 5672 and the web console on 15672. |
| `vaultwarden-caddy` | Security | A Vaultwarden password manager (Bitwarden-compatible) on one VM and a Caddy reverse proxy with a local HTTPS certificate on another; HTTPS is forwarded on 8443. |
| `garage` | Storage | A single-node Garage object store with an S3-compatible API, a bucket and an access key created at first boot; the S3 API is forwarded on 3900 and the admin API on 3903. |
| `ansible-lab` | DevOps | An Ansible control node with two managed Ubuntu nodes, an inventory using compose DNS names and a sample playbook that installs nginx. |
| `k3s-cluster` | Containers | A k3s control-plane VM and two agent VMs that join it through compose DNS; the API is forwarded on 6443, the ingress on 8080 and 8443. |
| `prometheus-grafana` | Monitoring | Prometheus and Grafana on one VM scraping node_exporter on itself and on two other VMs; Prometheus is forwarded on 9090 and Grafana on 3000. |
| `postgres-patroni` | Database | Two PostgreSQL nodes managed by Patroni with an etcd store, and an HAProxy VM that routes port 5000 to the primary (5001 to the replicas, 7000 for its status page). |
| `nextcloud` | Storage | A Nextcloud file-sync and collaboration server from the official snap, with an administrator account; the web UI is forwarded on 8080. |
| `lamp` | Web | Apache with PHP on one VM and MariaDB on another, wired together through compose DNS. |
| `lemp` | Web | Nginx with PHP-FPM on one VM and MariaDB on another, wired together through compose DNS. |
| `nodejs-redis` | Web | A small Node.js HTTP app (hit counter) running as a systemd service, backed by a Redis VM. |
| `python-postgres` | Web | A small Flask app (hit counter) running as a systemd service, backed by a PostgreSQL VM. |
| `alpine-dev` | Development | A single Alpine Linux 3.24 VM with the usual build tools, Git and Python ready to use; ports 3000 and 8000 are forwarded to the host for dev servers. |
| `docker-host-alpine` | Containers | An Alpine Linux VM running the Docker engine and the compose plugin, with the default user in the docker group; ports 8080 and 8443 and the Docker socket are forwarded to the host. |
| `redis-alpine` | Database | Redis from the Alpine repositories, reachable from the host and from the other VMs, protected by a password. |
| `postgres-alpine` | Database | PostgreSQL 18 from the Alpine repositories, listening on every interface with an application role and database. |
| `lemp-alpine` | Web | Nginx with PHP-FPM on one Alpine VM and MariaDB on another, wired together through compose DNS. |
| `prometheus-grafana-alpine` | Monitoring | Prometheus and Grafana on one Alpine VM scraping node_exporter on itself and on two other VMs; Prometheus is forwarded on 9090 and Grafana on 3000. |

Les modèles `*-alpine` reprennent des piles Ubuntu sur Alpine Linux 3.24 (`image: alias:alpine324`, l'image cloud du catalogue `VMImages.json`, résolue pour l'architecture de l'hôte ; l'image `images:alpine` de linuxcontainers.org n'a pas cloud-init) : paquets `apk`, services OpenRC (`rc-service`, `rc-update`), compte `alpine`, bibliothèque C musl. Ils sont écrits d'après le contenu des paquets Alpine et n'ont pas été démarrés sur une VM.

> **Attention : Alpine n'est pas adapté à cloud-init et peut ne pas fonctionner comme prévu.** Les images Alpine de linuxcontainers.org (`images:alpine/…`) n'ont pas cloud-init du tout : `packages:`, `write_files:` et `post_commands:` ne s'y exécutent jamais, et `alias:alpine324` n'est qu'un contournement (l'image cloud du catalogue, dont la prise en charge de cloud-init n'est pas celle des autres distributions et n'a pas été vérifiée). Ces modèles n'ont jamais été démarrés ; préférez les modèles Ubuntu pour un résultat fiable, et considérez la prise en charge d'Alpine comme expérimentale (elle pourrait être retirée).

Les modèles qui servent quelque chose redirigent leurs ports vers l'hôte avec `ports:` (PostgreSQL 5432, Redis 6379, RabbitMQ 5672/15672, les piles web 8080 ou 3000, l'API Kubernetes de `k3s` 6443 et son ingress 8080/8443, les ports 8080/8443 de `docker-host` pour les conteneurs publiés, 3000/8000 de `ubuntu-dev` pour les serveurs de développement, Gitea 3000 et 2222 pour Git en SSH, Nextcloud 8080, Vaultwarden derrière Caddy en HTTPS sur 8443, l'API S3 de Garage 3900 et son API d'administration 3903). `docker-host` redirige aussi le socket Docker de l'invité vers `~/.docker/run/docker.sock` sur l'hôte avec `sockets:` : `export DOCKER_HOST=unix://$HOME/.docker/run/docker.sock` suffit alors pour que le client `docker` du Mac pilote le moteur de la VM (cet accès équivaut à root dans la VM). Caker crée le répertoire du socket s'il n'existe pas ; ce chemin est aussi celui de Docker Desktop, il ne faut donc pas faire tourner les deux ensemble.

Les modèles sont des points de départ non validés sur une machine de chaque famille : lisez-les avant `compose up`, ils installent des paquets et exécutent des commandes dans les nouvelles VM. Pour ajouter un modèle, voir [Développement](development).

## App Caker (interface graphique)

Au-delà de la CLI, l'app `caker` offre une gestion complète de Compose dans son interface — disponible dans tous les modes de connexion, y compris `.app` (VM embarquées dans le processus, sans `caked` séparé), puisque la logique Compose ne dépend d'aucun processus serveur.

- **Catégorie « Compose » de la barre latérale** — liste tous les projets enregistrés (mise à jour toutes les 3 secondes, il n'y a pas de mécanisme de notification push pour Compose). Chaque ligne affiche un résumé (« n/m en cours »), un indicateur d'état, et propose Éditer / Démarrer-ou-Arrêter / Supprimer une fois sélectionnée. Un panneau de détail affiche le statut de chaque service individuellement. Sans service `caked` (mode `.app`), Démarrer, Arrêter et Supprimer exécutent le `caked compose up`/`down`/`rm` embarqué dans l'application ; les VM démarrées depuis leur propre fenêtre, que l'application fait tourner elle-même, sont d'abord arrêtées par elle. Si elle ne peut pas demander à l'invité d'une telle VM de s'arrêter (pas d'agent, par exemple), Arrêter et Supprimer échouent pour celle-ci : arrêtez-la depuis sa fenêtre.
- **Éditeur Compose** — un éditeur YAML brut plutôt qu'un formulaire structuré complet (la richesse polymorphe du format — formes courtes/longues pour `depends_on`/`environment`/`ports`/`volumes` — rendrait un formulaire complet disproportionné pour une première version). Pré-rempli avec le modèle par défaut pour un nouveau projet, ou la définition enregistrée du projet existant pour une édition (le `compose.yml` d'origine et ses commentaires ne sont pas conservés ; avec un `caked` ancien, seuls le nom et l'image de chaque service sont restaurés). Un indicateur « Analyse OK » / « Erreur d'analyse : … » se met à jour en direct pendant la frappe ; « Enregistrer et démarrer » relance simplement `compose up` avec la définition éditée : les nouveaux services sont construits, ceux dont la VM existe déjà sont seulement démarrés (voir `compose up`). Sans service `caked` (mode `.app`), l'application exécute pour cela le `caked compose up` qu'elle embarque. Un petit formulaire « Ajouter un service » insère un bloc YAML préformaté sans avoir à éditer le YAML brut pour un ajout simple.
- **Bibliothèque de modèles** — le bouton « Bibliothèque » de la barre d'outils (et « Parcourir la bibliothèque de modèles » quand la liste est vide) ouvre la bibliothèque : recherche, filtre par catégorie, aperçu du YAML, « Utiliser le modèle » (ouvre l'éditeur Compose pré-rempli) ou « Enregistrer sous… », et « Synchroniser » pour la mettre à jour depuis GitHub. Le menu à droite du sélecteur de bibliothèque crée une bibliothèque personnelle, y ajoute un modèle, l'affiche dans le Finder ou la supprime ; dans une bibliothèque personnelle, le menu « Actions » (et le menu contextuel d'un modèle) permet de modifier un modèle (id, nom, catégorie, résumé, étiquettes et texte compose, vérifiés en direct) ou de le supprimer, et « Copier dans la bibliothèque » copie n'importe quel modèle dans une de vos bibliothèques.
- **Extras de la barre de menus** — un sous-menu « Compose » liste les projets enregistrés avec des actions Ouvrir/Démarrer/Arrêter par projet, plus un élément « Nouveau projet compose… » qui ouvre directement l'éditeur.

## Résolution DNS entre services

Un service peut joindre un autre service du même projet par son nom, à l'adresse `<service>.<projet>.compose.internal` (par ex. `mariadb.myapp.compose.internal`) — pas besoin de récupérer une IP à la main dans `environment:`. **Toute VM, pas seulement les services compose, est également résolvable par son simple nom** : `<nomvm>.compose.internal` (par ex. `myvm.compose.internal`) fonctionne pour n'importe quelle VM en cours d'exécution, qu'elle appartienne ou non à un projet compose. `caked` fait tourner un petit résolveur DNS lié à l'adresse de la passerelle du réseau partagé `default` (celui passé à `caked networks run`) — le réseau que **chaque** VM possède déjà, quel que soit son système ou son réseau `driver:` principal — et il répond lui-même pour ce domaine synthétique. Dans la version à télécharger, c'est aussi le **serveur DNS principal du réseau** : le DHCP distribue la passerelle comme serveur DNS (port 53), et tout nom hors du domaine synthétique est transmis aux résolveurs de l'hôte (`/etc/resolv.conf`, hors boucle locale et passerelle) puis la réponse est relayée. Un nom du domaine que personne n'a enregistré reçoit `NXDOMAIN` en local, jamais transmis. Au plus 64 requêtes transmises sont en cours à la fois ; au-delà, le résolveur répond `SERVFAIL` immédiatement. La transmission se fait en UDP uniquement (pas de nouvel essai en TCP pour une réponse tronquée). Avec la version App Store, ou un réseau qui reste sur le DHCP de vmnet, le résolveur ne répond que pour le domaine synthétique et refuse le reste, et la configuration de l'invité ne route que ce domaine vers lui.

**Le domaine (`compose.internal` par défaut) est configurable** dans Caker.app, sous Réglages avancés → section « Compose » → champ « Domaine ». Ce changement ne s'applique qu'aux VM construites après la modification : une VM déjà provisionnée garde l'ancien domaine tant qu'elle n'est pas reconstruite.

**Le résolveur est lié au réseau.** Il n'y a plus de processus `caked dns` à démarrer : chaque réseau partagé dont l'option DNS est activée (`--dns` pour `networks create`/`configure`, case « Activer le DNS » dans Caker.app) lance son propre résolveur, attaché à l'adresse de passerelle de ce réseau, tant que le réseau tourne. Le réseau par défaut (`default`, `192.168.32.0/24` par défaut, modifiable dans Réglages avancés → « Réseau par défaut », pris en compte au prochain démarrage) l'active toujours. Ce réseau est un réseau partagé sans isolation (il remplace le réseau NAT d'Apple) : les VM peuvent donc se joindre entre elles. Les anciens noms `nat` et `NAT shared network` sont automatiquement convertis en `default`. Dans un fichier compose, `networks: [default]` reste le réseau implicite de Docker (interface pontée par défaut) ; utilisez `networks: [nat]` pour le réseau partagé.

**DHCP.** Dans la version à télécharger, caked sert lui-même le DHCP sur les réseaux qu'il fait tourner en root (réseaux partagés et hôte, macOS 26 et suivants) : le serveur DHCP de vmnet est désactivé et chaque réseau lance **son propre serveur DHCP avec sa propre table de baux**, `<CAKE_HOME>/net/<réseau>/dhcpd_leases` (même format que le `/var/db/dhcpd_leases` de vmnet). Les baux de réseaux différents sont donc indépendants, `--dhcp-lease` du réseau est sa durée de bail, et la plage va de l'adresse suivant la passerelle jusqu'à `--dhcp-end`. Le serveur lit le pont du réseau avec BPF au lieu de lier l'UDP 67 (macOS garde un socket launchd sur ce port) ; il exige donc root et démarre dès que la première VM se connecte au réseau. `CAKED_VMNET_DHCP=vmnet` conserve le DHCP de vmnet sur un réseau. Les réseaux pontés, les exécutions sans root, macOS 15 et la version App Store gardent le DHCP de vmnet.

**Configuration de l'invité.** Dans la version à télécharger, il n'y en a aucune : le DHCP donne à l'invité la passerelle comme serveur DNS et le domaine compose comme domaine de recherche. Dans la **version App Store** (sandbox : pas de root, pas de serveur DHCP embarqué), l'invité est configuré de l'intérieur, par le script d'installation de l'agent ou le `post_boot_command` des modèles PackerLite Linux fournis : un fichier `systemd-resolved` qui route uniquement ce domaine vers la passerelle (port 28053) ou, sous Alpine, un `dnsmasq` local. Dans la version à télécharger, cette configuration de l'intérieur est aussi appliquée quand l'hôte laisse les réseaux sur le DHCP de vmnet (macOS 15, `CAKED_VMNET_DHCP=vmnet`), décidé à la construction de l'invité ; un réseau ponté n'a pas de résolveur. Seules les VM construites après un changement de domaine ou d'adresse de passerelle en tiennent compte.

**Limites.** Vérifié sur de vrais réseaux vmnet avec un invité simulé (bail DHCP, nom local, nom transmis via la passerelle sur le port 53), mais pas encore avec une vraie paire de VM ; la configuration de l'invité de la version App Store n'a pas été exécutée dans la sandbox ; les images minimales sans `systemd-resolved` (certaines Debian/EL) n'y reçoivent la configuration qu'au mieux. Le nom d'hôte DHCP d'un client n'est conservé que s'il est valide (lettres, chiffres, `-`, `.`, `_`, 63 octets au plus).

Fonctionnement interne détaillé, mise en garde sur la portée non testée de bout en bout (VM à VM sur le réseau par défaut) et code source : voir la section « Compose DNS » de `CLAUDE.md`.

## Différences avec Docker Compose

| Fonctionnalité | Docker Compose | Caker compose |
| --- | --- | --- |
| Runtime | Démon de conteneurs | VM Apple Virtualization.framework |
| Extensions VM | Non | `disk`, `disk_format`, `user`, `password`, `nested`, `autostart`, `ifnames`, `dynamic_port_forwarding`, `ssh_authorized_key`, `ssh_password_auth`, `sockets`, `packages`, `package_update`, `package_upgrade`, `write_files`, `post_commands` |
| `restart` | Politique appliquée | Accepté, non appliqué |
| `deploy.replicas`, `deploy.resources.reservations` | Appliqués | Acceptés, non appliqués — une seule VM par service, seules les `limits` sont utilisées |
| Conditions `depends_on` | Appliquées | Ordre uniquement — les conditions sont acceptées mais non vérifiées |
| Clé `build:` | Build depuis un Dockerfile | Non pris en charge — utilisez `image:` avec une URL d'image cloud ou un alias simplestream |
| Volumes nommés | Gérés par Docker | Non pris en charge — utilisez des montages liés dans `volumes:` |
| `--detach` | Arrière-plan | Toujours en arrière-plan (les VM sont durables) |
| `ls` | Liste les conteneurs | Liste les projets compose enregistrés |

## Exemples

### Démarrer une stack à deux VM

```bash
# Initialiser
cd myproject
cakectl compose init
# Éditer compose.yml…
cakectl compose up
```

### Démarrer un seul service

```bash
cakectl compose up app
```

### Reconstruire depuis un chemin de fichier personnalisé

```bash
cakectl compose up -f ./infra/staging.yml
```

### Inspecter une VM de service directement

```bash
cakectl infos compose-myproject-app
cakectl exec compose-myproject-app -- uname -a
```

### Tout arrêter et nettoyer

```bash
# Arrêter les services (conserver les VM)
cakectl compose down

# Arrêter et supprimer les VM, retirer le projet du registre
cakectl compose rm --stop
```

### Lister tous les projets compose

```bash
cakectl compose ls
```

</div>

<div class="lang-en" style="display:block" markdown="1">

# Compose

Caker compose lets you define and manage multi-VM environments from a `compose.yml` file, using a format compatible with Docker Compose.

For one or two development VMs tied to a repository, the lighter [`.cakerenv`](cakerenv) format (`cakectl init/up/down`) may be enough — see the [comparison of the two formats](cakerenv#choosing-between-cakerenv-and-compose).

## Quick start

```bash
# Generate a template compose.yml in the current directory
cakectl compose init

# Edit compose.yml, then start all services
cakectl compose up

# Check status
cakectl compose ps

# Stop all services
cakectl compose down

# Remove all service VMs
cakectl compose rm --stop
```

The template `compose init` generates is a full two-VM example (MariaDB + phpMyAdmin, works on both arm64 and amd64), shipped inside Caker as a `compose-template.yml` file — MariaDB creates a dedicated `MYSQL_USER`/`MYSQL_PASSWORD` account for logging in to phpMyAdmin, and phpMyAdmin accepts any server or the one given by `PMA_HOST` — see "Packages", "Extra files", and "Post-install commands" below for how it installs each via `packages`/`write_files`/`post_commands`.

## File lookup order

When `-f` is not specified, Caker looks for a compose file in the current directory in this order:

1. `compose.yml`
2. `compose.yaml`
3. `docker-compose.yml`
4. `docker-compose.yaml`

## compose.yml format

```yaml
name: myproject          # project name — also used as VM name prefix
autostart: true          # Caker extension: the project's VMs start with caked (default true)

services:
  app:
    image: ubuntu:26.04  # cloud image; same syntax as cakectl build (or `alias:<id>`, see below)
    ports:
      - "3000:3000"      # host:container[/proto] — TCP by default
      - "8080:80/tcp"
    sockets:             # Caker extension: unix socket forwarding
      - "/tmp/docker.sock:/var/run/docker.sock"
      - "/tmp/host.sock:/tmp/guest.sock/udp"
    volumes:
      - ".:/workspace"   # host:guest virtio-FS mount
    environment:         # injected into /etc/environment via cloud-init
      - NODE_ENV=production
      - DEBUG=1
    networks:
      - default          # named network defined in the networks: section
    depends_on:
      - database         # start database before app (list or condition map)
    deploy:
      resources:
        limits:
          cpus: "2"      # vCPU count
          memory: 2048M  # RAM: M/MB, G/GB
    hostname: app-host   # guest hostname
    restart: "no"        # accepted but informational only (VMs, not containers)

    # Caker VM extensions (not part of Docker Compose spec):
    disk: 20             # root disk size in GiB (default 10)
    user: ubuntu         # guest username for exec/sh
    password: ubuntu     # guest password
    nested: false        # enable nested virtualisation
    autostart: false     # don't start this VM with caked (wins over the root `autostart`)
    disk_format: raw     # disk format (default: Caker's default format)
    ifnames: true        # predictable network interface names (default true)
    dynamic_port_forwarding: false  # dynamic port forwarding (default false)
    ssh_authorized_key: ~/.ssh/id_ed25519.pub  # SSH public key, or path to a file holding one
    packages:            # apt/dnf/apk/zypper packages installed via cloud-init at build
      - git
      - curl
    write_files:         # extra files written into the guest via cloud-init
      - path: /etc/myapp/app.conf
        content: "key = value"   # inline text …
      - path: /etc/myapp/from-host.conf
        source: ./app.conf       # … or a file read from the host (resolved like `volumes:`)
    post_commands:       # run after packages/write_files, via cloud-init
      - systemctl enable --now docker

  database:
    image: ubuntu:26.04
    environment:
      POSTGRES_PASSWORD: secret
    networks:
      - default
    deploy:
      resources:
        limits:
          cpus: "2"
          memory: 4096M
    disk: 40
    user: ubuntu
    password: ubuntu

networks:
  default:
    driver: bridge       # attaches the VM to a physical/bridged network — see "Networks" below
```

### Service image (`image`)

`image:` takes the same references as `cakectl build` (`ubuntu:26.04`, a cloud image URL). Prefixed with `alias:`, it names an id of the `VMImages.json` catalog (`cakectl aliases` lists them), like `cakectl build --alias`: `image: alias:alpine324`. An unknown id makes `compose up` fail before the first VM is built; CPU and memory are raised to the catalog entry's minimum, never lowering a higher value.

### VM naming

Each service is provisioned as a VM named `compose-<projectName>-<serviceName>`. For example, a project named `myproject` with a service named `app` creates a VM called `compose-myproject-app`. You can inspect it with `cakectl infos compose-myproject-app`.

### depends_on

Both short and long forms are supported:

```yaml
# Short form
depends_on:
  - database

# Long form (condition is accepted but not enforced — Caker starts in order regardless)
depends_on:
  database:
    condition: service_healthy
```

### Memory syntax

`deploy.resources.limits.memory` accepts:

| Value | Meaning |
| --- | --- |
| `2048M` / `2048MB` | 2048 MiB |
| `2G` / `2GB` | 2048 MiB |
| `2048` | 2048 MiB (bare integer) |

### Ports and volumes

`ports:` accepts `host:guest[/tcp|udp|both]` (or a single port, used on both sides); anything else — a host address (`127.0.0.1:8080:80`, `host_ip:` in the long form), a port range, an unknown protocol — is rejected with an error rather than silently turned into a different forward. An unparseable `sockets:` entry is rejected the same way; the host directory of a socket (for example `~/.docker/run`) is created when it is missing.

`volumes:` accepts `host:guest`; Docker's `:ro` (or `read_only: true` in the long form) makes the share read-only.

### Networks

`driver: bridge` always attaches the VM to a **real physical/bridged network** — in Apple Virtualization.framework's sense of "bridged," not Docker's own sense (a private, host-only virtual switch). Caker has no equivalent of Docker's own "bridge" driver, so there is nothing to *create* here, only an existing interface to reference.

The target name resolves as follows:

- If the network declares a `name:` field, that wins — typically paired with `external: true`, to point at an interface that already exists.
- Otherwise, the network's own **key** is used directly as a physical interface identifier (e.g. `en0`) — Caker verifies that interface actually exists on the host and fails immediately if it doesn't (`compose up` returns a clear error instead of starting the VM with no network device).
- Exception: the reserved key **`default`** (Docker Compose's own implicit-network convention — also what `compose init`'s own template uses) resolves to Caker's configured default bridged interface (set under `caker` → Advanced Settings → "Bridged network") — there's no way to infer which host NIC a bare `default` network should bridge to. An undeclared `default` (no top-level `networks:` entry at all, or a bare `default:`) resolves the same way, as Docker Compose's implicit network.

When `external: true`, Caker just attaches the service VM to the already-existing interface, with no further validation.

### Packages (`packages`)

A Caker VM extension: a list of packages (`apt`/`dnf`/`apk`/`zypper`, depending on the image's distro) installed via cloud-init on the VM's very first boot, before `compose up` considers it ready. Whenever `packages:` is set, Caker refreshes the package index first by default (see `package_update` below to turn that off) — without it, the install can fail against a stale or empty index on a freshly created image.

```yaml
packages:
  - git
  - curl
```

`package_update` (another Caker VM extension) controls refreshing the package index before installing. By default it's turned on automatically whenever `packages:` or `package_upgrade:` is set; an explicit value always wins, in both directions:

- `package_update: true` forces the refresh even with no `packages:` — useful for a service that installs everything from `post_commands:` (like `phpmyadmin` in the template `compose init` generates), which would otherwise start from a stale index.
- `package_update: false` turns off the implied refresh (a pre-populated local mirror, or a base image whose index is already fresh and where the round trip only slows the build down).

```yaml
package_update: true
```

`package_upgrade: true` (another Caker VM extension, independent of `packages:`) upgrades **every** already-installed package on the image, not just the ones listed — unlike the index refresh, this is never turned on automatically: a full-system upgrade has a real cost (slower builds, a less reproducible image), so it's opt-in.

```yaml
package_upgrade: true
```

### Extra files (`write_files`)

Another Caker VM extension: a list of files written into the guest via cloud-init on first boot. Each entry gives `path:` and exactly one of `content:` (inline text) or `source:` (a path read from the **host**, resolved the same way `volumes:`'s host side already is — relative to the current directory); `permissions:`, `owner:`, and `append:` are optional.

```yaml
write_files:
  - path: /etc/myapp/app.conf
    content: "key = value"
    permissions: "0644"
  - path: /etc/myapp/from-host.conf
    source: ./app.conf
    append: true
```

A `source:` file that isn't valid UTF-8 text is base64-encoded automatically (`encoding: b64`) instead of failing the build — so a small binary file works too.

### Post-install commands (`post_commands`)

Another Caker VM extension: a list of shell commands run via cloud-init **after** packages are installed and files are written (cloud-init's own `runcmd` always executes in the last boot stage, regardless of section order in the file).

```yaml
post_commands:
  - systemctl enable --now docker
  - usermod -aG docker ubuntu
```

`packages`, `write_files`, `post_commands`, and `environment` all share the same cloud-init `user-data` document — they're combined into one file at build time (including the `/etc/environment` file `environment` itself generates, merged into the same `write_files:` key as your own entries), so you can use them together without conflict.

### Autostart (`autostart`)

VMs created by compose start with `caked`. `autostart: false` at the root of the file turns that off for the whole project; a service's own `autostart` wins over the root one.

It is applied when the VM is built: an existing VM keeps its setting, change it with `cakectl configure <vm> --autostart false`. `compose down` doesn't change it: a VM with autostart on starts again the next time `caked` starts.

### Other VM extensions

A few more optional Caker VM extensions:

- `disk_format` — the VM's disk format (`raw`, etc.); defaults to Caker's default format.
- `ifnames` — predictable network interface names inside the guest; `true` by default.
- `dynamic_port_forwarding` — turns on dynamic port forwarding; `false` by default.
- `ssh_password_auth` — allows SSH password authentication for the guest account (cloud-init's `ssh_pwauth`); `false` by default, in which case only an SSH key can log in.
- `ssh_authorized_key` — an SSH public key (`ssh-ed25519 AAAA…`) **or the path to a file** holding one (`~` is expanded). A path is read and trimmed as soon as the file is loaded: a missing file makes `compose up` fail immediately, before any VM in the stack is built.

When `user`/`password` are omitted, the guest is created with `admin`/`admin`.

## Subcommands

> If `caked` is running as a service, use `cakectl compose`. If running `caked` directly (no service), use `caked compose`.

### `compose up`

Create the missing VMs, then start the services in `depends_on` order: no VM is started until all of them are built.

A service is started only once **cloud-init has ended** in the VM of the previous one (not merely once its IP is known): its `packages` and `post_commands` have then run, except in the cases below. `up` waits for the last one too.

- If cloud-init ends with errors, part of that work may have failed: `up` goes on and says so in its output (see `/var/log/cloud-init-output.log` in the VM).
- If cloud-init is still running after 30 minutes, if the VM stops, or if the agent of a newly built VM stays silent for the `--wait-ip-timeout` duration, `up` fails and the next services are not started.
- For a VM that already existed and whose agent stays silent, the end of cloud-init is unknown: `up` says so and goes on.
- VMs without cloud-init (macOS, Windows, a hand-installed ISO) are not waited for.

```
cakectl compose up [-f <file> | -n <name>] [--wait-ip-timeout <seconds>] [services...]
caked    compose up [-f <file> | -n <name>] [--wait-ip-timeout <seconds>] [services...]
```

| Flag | Default | Description |
| --- | --- | --- |
| `-f, --file <path>` | auto-detect | Path to compose file |
| `-n, --name <name>` | — | Name of an already-registered project (see `compose ls`); used instead of the file |
| `--wait-ip-timeout <seconds>` | `180` | How long to wait for each VM's IP before giving up |
| `[services...]` | all | Limit to specific named services |

If a build fails, nothing is started. When `up` fails (building or starting), the VMs already built are recorded: running `compose up` again starts them without re-creating them, and builds the missing ones.

With `-n/--name`, `up` reads no file: it starts the already-registered project as it is, leaving its registered definition untouched. This is what the **Start** actions in Caker.app's sidebar and menu bar do (with no `caked` service, the app does it by running the `caked compose up -n <name>` it embeds). The project must appear in `compose ls`, otherwise `up` fails with `compose <name> not found`.

The file `up` reads replaces the definition registered for that project, so a service **added** to the file since the last `up` is built and started. A VM that is already built is never rebuilt, though: its hardware, disk, network and cloud-init configuration are fixed when it is created. If such a service's definition has changed, `up` only starts it and says so in its output — to apply the change, remove it (`compose rm`) and run `compose up` again. Likewise, a service **removed** from the file keeps its VM (which `down`/`rm`/`ps` no longer reach, since they walk the current definition) and `up` points that out.

Only one `up` at a time per project: while it runs, a second one is refused (`"<project>" is already starting`).

#### Cancelling `up`

A running `up` can be cancelled. It then undoes what it did:

- the VMs it **created** are stopped and **deleted**;
- the VMs that already existed and that it **started** are force-stopped (like `stop --force`), and kept;
- the VMs that were running before it keep running.

The project registry goes back to what it was (a new project is not registered). A VM that can't be stopped or deleted stays in the project and the message says so: `compose rm --stop` removes it. The cancel takes effect at once during a build or during the start of a VM this `up` created; while an existing VM is starting, it waits for that to end, then stops the VM. A forced stop is like cutting the power: what the VM had not yet written to its disk is lost.

To cancel:

- `cakectl compose up` and `caked compose up`: `Ctrl-C` (a second `Ctrl-C` quits without waiting for the cancel to finish);
- with a `caked` service: the `up` is listed in the tasks (`compose up <project>`); cancel it with `cakectl tasks cancel <id>` or from Caker.app's **Tasks** category;
- in Caker.app: the **Cancel** button of the Compose Editor, or the one shown with the progress in the list and the detail pane.

Losing the connection to the service (closing Caker.app, a network drop) does **not** cancel an `up` that `caked` runs.

### `compose down`

Stop services in reverse `depends_on` order.

```
cakectl compose down [-f <file> | -n <name>] [--force] [services...]
caked    compose down [-f <file> | -n <name>] [--force] [services...]
```

| Flag | Default | Description |
| --- | --- | --- |
| `-f, --file <path>` | auto-detect | Path to compose file |
| `-n, --name <name>` | — | Name of an already-registered project (see `compose ls`); used instead of the file |
| `--force` | off | Force stop without graceful shutdown |
| `[services...]` | all | Limit to specific named services |

### `compose ps`

Show status of services registered under this compose project.

The output lists the services (name, image, status); when the project isn't registered or the call fails, it prints the failure reason instead.

```
cakectl compose ps [-f <file> | -n <name>] [services...]
caked    compose ps [-f <file> | -n <name>] [services...]
```

| Flag | Default | Description |
| --- | --- | --- |
| `-f, --file <path>` | auto-detect | Path to compose file |
| `-n, --name <name>` | — | Name of an already-registered project (see `compose ls`); used instead of the file |
| `[services...]` | all | Limit to specific named services |

### `compose rm`

Remove (delete) service VMs and unregister the project.

```
cakectl compose rm [-f <file> | -n <name>] [--stop] [--force] [services...]
caked    compose rm [-f <file> | -n <name>] [--stop] [--force] [services...]
```

| Flag | Default | Description |
| --- | --- | --- |
| `-f, --file <path>` | auto-detect | Path to compose file |
| `-n, --name <name>` | — | Name of an already-registered project (see `compose ls`); used instead of the file |
| `--stop` | off | Stop running services before removing |
| `--force` | off | Force stop without graceful shutdown (only has an effect with `--stop`) |
| `[services...]` | all | Limit to specific named services |

### `compose ls`

List all registered compose projects and their service status.

```
cakectl compose ls
```

This command does not need a compose file — it reads the global project registry.

### `compose edit`

Rebuilds a registered project's definition from the registry (`compose.json`), opens it in `$VISUAL`/`$EDITOR` (`vi` by default) and, if it changed, applies it with `compose up` (the edited definition replaces the registered one). The registry does not keep the original `compose.yml`, so comments and formatting are not restored.

```
cakectl compose edit [-o <path>] [--wait-ip-timeout <seconds>] <name>
caked    compose edit [-o <path>] [--wait-ip-timeout <seconds>] <name>
```

| Option | Default | Description |
| --- | --- | --- |
| `-o, --output <path>` | none | Write the definition to this file instead of editing it (nothing is applied) |
| `--wait-ip-timeout <seconds>` | 180 | Max time to wait for the IP |
| `<name>` | required | Name of the registered project |

The project name cannot change. If the edit is invalid, the error names the temporary file where it was kept. `cakectl compose edit` asks a `caked` that returns the registered definition; against an older `caked` it fails rather than apply a partial reconstruction.

### `compose init`

Write a commented `compose.yml` template in the current directory.

```
cakectl compose init [--force]
caked    compose init [--force]
```

| Flag | Default | Description |
| --- | --- | --- |
| `-f, --force` | off | Overwrite an existing `compose.yml` |

### `compose library`

A library of `compose.yml` templates for what developers set up most often. Each template is a plain `.yml` file that is easy to read and edit. The library ships with Caker (the `compose-library` folder, like `VMImages.json` for images) and `library sync` updates it from the `main` branch of the GitHub repository into `<CAKE_HOME>/compose-library/`, which then takes precedence over the bundled copy; the files in that folder can be edited by hand (the next `sync` overwrites the ones it downloads, and leaves the ones you added). Until the templates are published on `main`, the sync says so and the bundled copy stays in use.

These commands work on the machine they are typed on and never go through `caked`: `clone` writes the `compose.yml` into your directory, where `compose up` reads it.

```
cakectl compose library [list] [-c category] [words…] [--format text|json]
cakectl compose library show <id> [--format text|json]
cakectl compose library clone <id> [-n name] [-o path] [-f]
cakectl compose library sync [--format text|json]
cakectl compose library libraries [--format text|json]
cakectl compose library create <library>
cakectl compose library delete <library> [-f]
cakectl compose library add <library> [file] [--from <id> [--from-library <library>]] [--id …] [--name …] [-c …] [--summary …] [--tags …] [-f]
cakectl compose library edit <library> <id> [--file path] [--id …] [--name …] [-c …] [--summary …] [--tags …]
cakectl compose library remove <library> <id>
caked   compose library …                       # same subcommands
```

| Subcommand | Description |
| --- | --- |
| `list` | List the templates; `-c` filters by category, words filter on the id, name, summary, category and tags |
| `show <id>` | Print a template's `compose.yml`, to read it before cloning it |
| `clone <id>` | Write the template as `compose.yml` in the current directory (`-o`: file or directory; `-f`: overwrite). `-n` renames the project, including the compose DNS names services use to find each other (`db.lamp.compose.internal`) |
| `sync` (alias `update`) | Update the library from GitHub. A downloaded library is only installed when every template is valid |
| `libraries` | List your custom libraries and how many templates each one holds |
| `create <library>` | Create an empty custom library (lowercase letters, digits and hyphens) |
| `delete <library>` | Delete a custom library; when it still holds templates, `-f` is needed and deletes them with it |
| `add <library> [file]` | Add a compose file (the `compose.yml` of the current directory by default) to a library, or copy a template of another library with `--from`. The id defaults to the project name and the category to `Custom`; `--id`, `--name`, `-c`, `--summary` and `--tags` (comma-separated) set them. `-f` replaces a template with the same id |
| `edit <library> <id>` | Without options, open the template file (its `# library-*` lines and its compose text) in `$VISUAL`/`$EDITOR` and save it when it changed. `--file` replaces the compose text, the metadata options change the metadata (a new `--id` renames the file) |
| `remove <library> <id>` (alias `rm`) | Remove a template from a custom library |

`list`, `show` and `clone` take `-l, --library <library>` to read a custom library, and `list --all` lists the bundled library and all of yours (with a `LIBRARY` column). Without `--library`, `show` and `clone` look in the bundled library first, then in the one custom library that has the id (several: `--library` is required).

A custom library is a `<CAKE_HOME>/compose-libraries/<library>/` folder of `<id>.yml` files in the bundled library's format (`# library-id`, `name`, `category`, `summary`, `tags` lines, a blank line, then the compose text); `sync` never touches it. A file edited by hand is read too; one that no longer validates is skipped and reported.

Bundled templates:

| Id | Category | What it is |
| --- | --- | --- |
| `docker-host` | Containers | An Ubuntu VM running the Docker engine and the compose plugin, with the default user in the docker group; ports 8080 and 8443 and the Docker socket are forwarded to the host. |
| `k3s` | Containers | A single-node k3s cluster; the Kubernetes API is forwarded to the host on port 6443, and the ingress (Traefik) on 8080 and 8443. |
| `mariadb-phpmyadmin` | Database | A MariaDB server and a phpMyAdmin web UI on a second VM that finds it through compose DNS. |
| `postgres` | Database | PostgreSQL from the Ubuntu archive, listening on every interface with an application role and database. |
| `redis` | Database | Redis from the Ubuntu archive, reachable from the host and from the other VMs, protected by a password. |
| `ubuntu-dev` | Development | A single Ubuntu 26.04 VM with the usual build tools, Git and Python ready to use; ports 3000 and 8000 are forwarded to the host for dev servers. |
| `gitea` | Development | A self-hosted Git forge (Gitea with SQLite and its built-in SSH server); the web UI is forwarded on 3000 and Git over SSH on 2222. |
| `rabbitmq` | Messaging | RabbitMQ with the management UI; AMQP is forwarded on 5672 and the web console on 15672. |
| `vaultwarden-caddy` | Security | A Vaultwarden password manager (Bitwarden-compatible) on one VM and a Caddy reverse proxy with a local HTTPS certificate on another; HTTPS is forwarded on 8443. |
| `garage` | Storage | A single-node Garage object store with an S3-compatible API, a bucket and an access key created at first boot; the S3 API is forwarded on 3900 and the admin API on 3903. |
| `ansible-lab` | DevOps | An Ansible control node with two managed Ubuntu nodes, an inventory using compose DNS names and a sample playbook that installs nginx. |
| `k3s-cluster` | Containers | A k3s control-plane VM and two agent VMs that join it through compose DNS; the API is forwarded on 6443, the ingress on 8080 and 8443. |
| `prometheus-grafana` | Monitoring | Prometheus and Grafana on one VM scraping node_exporter on itself and on two other VMs; Prometheus is forwarded on 9090 and Grafana on 3000. |
| `postgres-patroni` | Database | Two PostgreSQL nodes managed by Patroni with an etcd store, and an HAProxy VM that routes port 5000 to the primary (5001 to the replicas, 7000 for its status page). |
| `nextcloud` | Storage | A Nextcloud file-sync and collaboration server from the official snap, with an administrator account; the web UI is forwarded on 8080. |
| `lamp` | Web | Apache with PHP on one VM and MariaDB on another, wired together through compose DNS. |
| `lemp` | Web | Nginx with PHP-FPM on one VM and MariaDB on another, wired together through compose DNS. |
| `nodejs-redis` | Web | A small Node.js HTTP app (hit counter) running as a systemd service, backed by a Redis VM. |
| `python-postgres` | Web | A small Flask app (hit counter) running as a systemd service, backed by a PostgreSQL VM. |
| `alpine-dev` | Development | A single Alpine Linux 3.24 VM with the usual build tools, Git and Python ready to use; ports 3000 and 8000 are forwarded to the host for dev servers. |
| `docker-host-alpine` | Containers | An Alpine Linux VM running the Docker engine and the compose plugin, with the default user in the docker group; ports 8080 and 8443 and the Docker socket are forwarded to the host. |
| `redis-alpine` | Database | Redis from the Alpine repositories, reachable from the host and from the other VMs, protected by a password. |
| `postgres-alpine` | Database | PostgreSQL 18 from the Alpine repositories, listening on every interface with an application role and database. |
| `lemp-alpine` | Web | Nginx with PHP-FPM on one Alpine VM and MariaDB on another, wired together through compose DNS. |
| `prometheus-grafana-alpine` | Monitoring | Prometheus and Grafana on one Alpine VM scraping node_exporter on itself and on two other VMs; Prometheus is forwarded on 9090 and Grafana on 3000. |

The `*-alpine` templates are the Alpine Linux 3.24 counterparts of Ubuntu stacks (`image: alias:alpine324`, the `VMImages.json` catalog's cloud image, resolved for the host's architecture; linuxcontainers.org's `images:alpine` image has no cloud-init): `apk` packages, OpenRC services (`rc-service`, `rc-update`), an `alpine` account and the musl C library. They are written from the contents of the Alpine packages and have not been booted on a VM.

> **Warning: Alpine is not cloud-init friendly and may not work as expected.** The Alpine images from linuxcontainers.org (`images:alpine/…`) have no cloud-init at all: `packages:`, `write_files:` and `post_commands:` never run on them, and `alias:alpine324` is only a workaround (the catalog's cloud image, whose cloud-init support differs from other distributions and has not been verified). These templates have never been booted; prefer the Ubuntu templates for a reliable result, and treat Alpine support as experimental (it may be removed).

Templates that serve something forward their ports to the host with `ports:` (PostgreSQL 5432, Redis 6379, RabbitMQ 5672/15672, the web stacks 8080 or 3000, the `k3s` Kubernetes API 6443 and its ingress 8080/8443, `docker-host`'s 8080/8443 for published containers, `ubuntu-dev`'s 3000/8000 for dev servers, Gitea's 3000 and 2222 for Git over SSH, Nextcloud's 8080, Vaultwarden behind Caddy on HTTPS 8443, Garage's S3 API 3900 and admin API 3903). `docker-host` also forwards the guest's Docker socket to `~/.docker/run/docker.sock` on the host with `sockets:`, so `export DOCKER_HOST=unix://$HOME/.docker/run/docker.sock` is all the Mac's `docker` client needs to drive the VM's engine (that access is root-equivalent inside the VM). Caker creates the socket's directory when it is missing; the path is also Docker Desktop's, so don't run both together.

The templates are starting points that have not been booted on a machine of every family: read one before `compose up`, it installs packages and runs commands in the new VMs. To add a template, see [Development](development).

## Caker app (GUI)

Beyond the CLI, the `caker` app offers full Compose management in its own interface — available in every connection mode, including `.app` (VMs embedded in-process, no separate `caked`), since the Compose logic has no server-process dependency at all.

- **"Compose" sidebar category** — lists every registered project (polled every 3 seconds; there's no push-notification mechanism for Compose state). Each row shows a summary ("n/m running"), a status indicator, and offers Edit / Start-or-Stop / Delete once selected. A detail pane shows each service's individual status. With no `caked` service (`.app` mode), Start, Stop and Delete run the `caked compose up`/`down`/`rm` the app embeds; VMs started from their own window, which the app runs itself, are stopped by the app first. If it can't ask such a VM's guest to shut down (no agent, for example), Stop and Delete fail for it: stop it from its window.
- **Compose Editor** — a raw-YAML editor rather than a fully structured form (the format's polymorphic richness — short/long forms for `depends_on`/`environment`/`ports`/`volumes` — would make a complete structured form out of proportion for a first pass). Seeded from the default template for a new project, or the registered definition of an existing one for editing (the original `compose.yml` and its comments are not kept; against an older `caked` only each service's name and image are restored). A live "Parses OK" / "Parse error: …" indicator updates as you type; "Save & Start" simply re-runs `compose up` with the edited definition: new services are built, services whose VM already exists are only started (see `compose up`). With no `caked` service (`.app` mode), the app does this by running the `caked compose up` it embeds. A small "Add service" form inserts a formatted YAML block for a quick addition without hand-editing the raw YAML.
- **Template library** — the toolbar's "Library" button (and "Browse the template library" when the list is empty) opens the library: search, category filter, YAML preview, "Use template" (opens the Compose Editor pre-filled) or "Save as…", and "Sync" to update it from GitHub. The menu next to the library picker creates a custom library, adds a template to it, shows it in the Finder or deletes it; in a custom library, the "Actions" menu (and a template's context menu) edits a template (id, name, category, summary, tags and compose text, checked as you type) or deletes it, and "Copy to Library" copies any template into one of your libraries.
- **Menu bar extras** — a "Compose" submenu lists registered projects with per-project Open/Start/Stop actions, plus a "New compose project…" item that opens the editor directly.

## DNS resolution between services

A service can reach another service in the same project by name, at `<service>.<project>.compose.internal` (e.g. `mariadb.myapp.compose.internal`) — no need to hand-copy an IP into `environment:`. **Any VM, not just compose services, is also resolvable by its plain name**: `<vmname>.compose.internal` (e.g. `myvm.compose.internal`) works for any running VM, whether or not it belongs to a compose project. `caked` runs a small DNS resolver bound to the gateway address of the shared `default` network (the one passed to `caked networks run`) — the network **every** VM already has, regardless of its OS or its primary `driver:` — and it answers for that synthetic domain itself. In the direct-download build it is also the **main DNS server of the network**: DHCP hands the gateway out as DNS server (port 53), and every name outside the synthetic domain is forwarded to the host's own resolvers (`/etc/resolv.conf`, minus loopback and the gateway) and the answer relayed back. A name inside the domain that nobody registered gets `NXDOMAIN` locally, never forwarded. At most 64 forwarded queries are in flight at once; past that the resolver answers `SERVFAIL` immediately. Forwarding is UDP only (no TCP retry for a truncated answer). With the App Store build, or any network that stays on vmnet's DHCP, the resolver only answers for the synthetic domain and refuses the rest, and the guest setup routes just that domain to it.

**The domain (`compose.internal` by default) is configurable** in Caker.app, under Advanced Settings → "Compose" section → "Domain" field. Only virtual machines built after the change pick up the new domain — an already-provisioned VM keeps using the domain it was built with until rebuilt.

**The resolver belongs to the network.** There is no `caked dns` process to start any more: every shared network with DNS enabled (`--dns` on `networks create`/`configure`, the "Enable DNS" toggle in Caker.app) runs its own resolver, bound to that network's gateway address, for as long as the network runs. The default network (`default`, `192.168.32.0/24` unless changed in Advanced Settings → "Default network", applied on next restart) always has it on. That network is a shared network without isolation (it replaces Apple's NAT network), so VMs can reach each other. The old names `nat` and `NAT shared network` are converted to `default` automatically. In a compose file `networks: [default]` is still Docker's implicit network (the default bridged interface); use `networks: [nat]` for the shared network.

**DHCP.** In the direct-download build, caked serves DHCP itself on the networks it runs as root (shared and host networks, macOS 26 and later): vmnet's own DHCP server is switched off and each network runs **its own DHCP server with its own lease table**, `<CAKE_HOME>/net/<network>/dhcpd_leases` (same format as vmnet's `/var/db/dhcpd_leases`). Leases of different networks are therefore independent, the network's `--dhcp-lease` is its lease time, and the pool runs from the address after the gateway to `--dhcp-end`. The server reads the network's bridge with BPF rather than binding UDP 67 (macOS keeps a launchd-owned socket on that port), so it needs root and starts as soon as the first VM attaches to the network. Set `CAKED_VMNET_DHCP=vmnet` to keep vmnet's DHCP on a network. Bridged networks, non-root runs, macOS 15 and the App Store build keep vmnet's DHCP.

**Guest configuration.** In the direct-download build there is none: DHCP gives the guest the gateway as DNS server and the compose domain as search domain. In the **App Store build** (sandboxed: no root, no embedded DHCP server) the guest is configured from the inside instead, by the agent install script or the `post_boot_command` of the bundled Linux PackerLite templates: a `systemd-resolved` drop-in that routes only this domain to the gateway (port 28053) or, on Alpine, a local `dnsmasq`. The direct-download build also applies this in-guest wiring when the host leaves the networks on vmnet's DHCP (macOS 15, `CAKED_VMNET_DHCP=vmnet`), decided when the guest is built; a bridged network has no resolver. Only VMs built after a change of domain or gateway address pick it up.

**Limits.** Verified on live vmnet networks with a simulated guest (DHCP lease, local name, forwarded name through the gateway on port 53) but not yet with a real pair of VMs; the App Store build's guest configuration has not been run in the sandbox; minimal images without `systemd-resolved` (some Debian/EL) are configured on a best-effort basis there. A client's DHCP hostname is stored only if it is a valid host name (letters, digits, `-`, `.`, `_`, up to 63 bytes).

For the full mechanism, and the one caveat worth knowing (VM-to-VM traffic on the default network is reasoned from code, not yet verified end to end with a real two-VM boot), see the "Compose DNS" section of `CLAUDE.md`.

## Differences from Docker Compose

| Feature | Docker Compose | Caker compose |
| --- | --- | --- |
| Runtime | Container daemon | Apple Virtualization.framework VMs |
| VM extensions | No | `disk`, `disk_format`, `user`, `password`, `nested`, `autostart`, `ifnames`, `dynamic_port_forwarding`, `ssh_authorized_key`, `ssh_password_auth`, `sockets`, `packages`, `package_update`, `package_upgrade`, `write_files`, `post_commands` |
| `restart` | Enforced policy | Accepted, not enforced |
| `deploy.replicas`, `deploy.resources.reservations` | Enforced | Accepted, not applied — one VM per service, only `limits` are used |
| `depends_on` conditions | Enforced | Order only — conditions are accepted but not checked |
| `build:` key | Build from Dockerfile | Not supported — use `image:` with a cloud image URL or simplestream alias |
| Named volumes | Managed by Docker | Not supported — use bind mounts in `volumes:` |
| `--detach` | Background | Always in background (VMs are long-lived) |
| `ls` | Lists containers | Lists registered compose projects |

## Examples

### Start a two-VM stack

```bash
# Initialise
cd myproject
cakectl compose init
# Edit compose.yml…
cakectl compose up
```

### Start only one service

```bash
cakectl compose up app
```

### Rebuild from a custom file path

```bash
cakectl compose up -f ./infra/staging.yml
```

### Inspect a service VM directly

```bash
cakectl infos compose-myproject-app
cakectl exec compose-myproject-app -- uname -a
```

### Tear down and clean up

```bash
# Stop services (keep VMs)
cakectl compose down

# Stop and delete VMs, remove project from registry
cakectl compose rm --stop
```

### List all compose projects

```bash
cakectl compose ls
```

</div>

{% include lang-toggle.html %}
