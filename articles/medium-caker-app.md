# Caker.app: Running Linux, macOS and Windows Virtual Machines in a Native Mac App

*A tour of Caker's SwiftUI app, from creating a VM to running a multi-VM stack, without opening a terminal*

![Hero image](images/caker-app/01-hero-image.png)

---

Caker is an open-source toolchain for running virtual machines on macOS, built on Apple's Virtualization framework. It includes a daemon (`caked`) and a command-line client (`cakectl`), but this article is about the third piece: **Caker.app**, the desktop application.

The app does almost everything the command line does, through windows, sheets and menus. You can create a VM from a cloud image, an ISO (Linux or Windows 11) or a macOS restore image, watch it install itself, open its display or a terminal, run a Linux guest's applications as ordinary Mac windows, forward ports, share folders, and run several VMs together from a single YAML file. You never need to open Terminal, and if you do, the same VMs are available from `cakectl`. A companion **iPhone, iPad and Apple TV app** manages the VMs of a Mac from your pocket or your couch, as described [near the end](#caker-on-iphone-ipad-and-apple-tv).

Caker.app requires macOS 15 or later, and follows macOS 26's Liquid Glass design when it runs there. macOS guests require an Apple Silicon Mac, and a Windows 11 guest needs an ISO that matches your Mac (ARM on Apple Silicon, x64 on an Intel Mac). On an Intel Mac, Windows Server 2025 and Windows Server 2022 install the same way.

---

## The main window

The main window has a sidebar with one entry per kind of object:

| Sidebar entry | What it shows |
| --- | --- |
| **Virtual machines** | Your VMs, with a live screenshot of each one |
| **Networks** | The virtual networks VMs can attach to |
| **Cloud images** | Image servers (simplestreams remotes) and the images they publish |
| **My templates** | Golden images you created from your own VMs |
| **Image cache** | Images you have already downloaded |
| **Compose** | Multi-VM projects defined in a `compose.yml` |
| **Tasks** | Long-running builds in progress, when the app is connected to a `caked` daemon |

The **Virtual machines** view has two layouts, selected from the toolbar.

**Mosaic** shows each VM as a tile with a live screenshot, its status, and its CPU, memory and disk. A single click selects a VM and a double-click opens it. The power button on each tile starts or stops it.

![Mosaic view](images/caker-app/02-mosaic-view.png)

**List** shows one row per VM, with a detail pane on the right: a large screenshot, the VM's resources, and buttons to open, start, stop, pause, duplicate, rename or delete it.

![List view with the detail pane](images/caker-app/03-list-view-with-the-detail-pane.png)

Every VM also has a context menu with the same actions (Open, Start or Resume, Stop, Pause, Duplicate, Rename, Delete), in both layouts.

---

## Creating a virtual machine

**File → New virtual machine** opens a wizard with eight steps, shown as icons in the window's toolbar: **Name**, **Choose OS**, **CPU & Ram**, **Sharing**, **Disk**, **Network**, **Ports** and **Sockets**. Only the first two need your attention for a typical Linux VM; the others have sensible defaults.

### Choosing what to install

The **Choose OS** step is where you pick the image. Its source can be:

- **qcow2**: a cloud image, picked from a list of preconfigured releases (Ubuntu, Debian, Fedora, CentOS Stream, openSUSE, Alpine), or any image URL you paste
- **iso**: a Linux installer, from a list of preconfigured ISOs or your own, or a Windows 11 ISO that you downloaded from Microsoft
- **ipsw**: a macOS restore image, from macOS 12 to macOS 27 (Apple Silicon only)
- **oci**: an image stored in an OCI registry such as GitHub Container Registry
- **template**: one of your own templates
- **stream**: an image published by a simplestreams server, such as `ubuntu:noble`
- **raw**: an existing disk image on your Mac

![Wizard, "Choose OS" step](images/caker-app/04-wizard-choose-os-step.png)

The same step holds the guest account: an **administrator name and password**, an optional **SSH public key**, and whether SSH accepts passwords. For cloud images, you can also attach your own **cloud-init user data** and **network configuration**.

### Windows 11

![Windows](images/caker-app/22-windows.png)

On an Intel Mac, Windows Server 2025 and Windows Server 2022 are supported as well, with the same wizard and the same unattended install.

When the ISO's file name contains `windows` (or `win11`), the wizard recognizes a Windows image and adds three Windows-only settings to the **Choose OS** step:

- **Product key**, optional, checked as you leave the field
- **Display buffer size**: the memory of the display driver, which limits how big the screen can get. The default holds a 5120×3200 display.
- **Log on automatically**: sign the account in at every start, not only the first one. Without it the guest waits at the lock screen after setup, and anything that needs a signed-in user, such as the display following your window's size, only starts once someone logs on. The password is then kept in the guest's registry in clear text, so the switch is off by default.
- **Use only WHQL-signed drivers**: installs only the drivers Microsoft signed (virtio-win's own). The desktop has no "Test Mode" watermark, but there is no sound, and the display keeps its size: the guest's window can't be resized, and **Refit display** is switched off and greyed out.

The wizard also raises the disk to at least 64 GiB. The rest works as for any other guest: pick **Configure automatically the system** and Caker does the install, as described below.

### Resources and options

Each catalog image declares the minimum CPU and memory it needs, and the wizard applies them for you. A macOS 26 guest, for example, starts at 6 CPUs and 8 GiB of RAM. If you know what you are doing, the **Allow override minimum resources** toggle lets you go lower.

The **CPU & Ram** step also has the VM's options: **Autostart** (start the VM when Caker starts), **Dynamic forward ports**, **Refit display** (resize the guest display to fit the window), **Nested virtualization**, predictable network interface names, and **Suspendable** for macOS guests. You also set the display size here.

![Wizard, "CPU & Ram" step](images/caker-app/05-wizard-cpu-ram-step.png)

The remaining steps are lists you fill in with **+**:

- **Sharing**: folders from your Mac, shared with the guest through Virtio-FS
- **Disk**: the root disk size and format (raw, or ASIF on macOS 26+), and extra disks
- **Network**: extra network interfaces (NAT, bridged, or a network you created)
- **Ports**: port forwarding from your Mac to the guest, Docker style (`8080:80/tcp`)
- **Sockets**: Unix sockets forwarded between your Mac and the guest

![Wizard, "Ports" step](images/caker-app/06-wizard-ports-step.png)

---

## Installations that finish themselves

Installing an OS from an ISO or a restore image normally means clicking through dozens of screens. When the source is an **ipsw** or an **iso**, the wizard shows a toggle, **Configure automatically the system** or **Auto configuration with provisioning**, that does it for you.

Caker then installs the OS and drives the first boot itself. It reads the VM's screen with Apple's Vision framework, then types and clicks through Setup Assistant on macOS, or through the installer on Linux. It creates your account, waits for the network, and installs Caker's guest agent. Built-in templates cover macOS 12 to 27, Fedora, CentOS Stream, RHEL, openSUSE, Debian, Alpine and Ubuntu.

For a distribution without a built-in template, the wizard asks for a template file. A **Provisioning variables** editor below the image picker lets you define values the template can use, such as subscription credentials. Values whose name contains "password" are masked.

While this runs, **the wizard shows the VM's screen live**, so you can see each screen being filled in.

![Wizard during an unattended macOS install](images/caker-app/07-wizard-during-an-unattended-macos-install.png)

**Windows 11 works differently.** Windows' installer shows nothing on Virtualization.framework, so there is no screen to read and the wizard shows the install's progress steps instead of the VM's screen. Caker prepares a bootable disk from the ISO, applies the Windows image itself, then finishes the setup on first boot and restarts the VM until it is done. That takes about seven minutes on an M4 Pro, in whatever language the ISO is: Caker reads the image's default language and uses it for the whole setup. The VM ends up with a display that follows the VM window's size, networking, shared folders, sound, an SSH server and the Caker agent. Windows needs drivers it does not ship, and Caker supplies test-signed builds, so the desktop shows a "Test Mode" watermark. There is no TPM (no BitLocker), and a reboot started from inside the guest stops the VM, so you start it again from the app.

If an installation fails, Caker keeps a short video of the run (`provision.mp4`, in the VM's folder) so you can see the screen it stopped on.

---

## The VM window

Double-clicking a VM opens it in its own window. The toolbar holds everything you need while the VM runs:

- A **status light**, and **Start**, **Stop** and **Resume** buttons. Hold **Option** while clicking Stop to force-stop the VM instead of asking the guest to shut down.
- **Pause** and **Restart**.
- **Create template**, to turn this VM into a reusable template.
- **Show cursor**, to show or hide your Mac's pointer over the VM.
- A **CPU usage graph**, once the guest agent is running.
- An **agent** button, to install or update Caker's guest agent.
- **Recovery mode**, for macOS guests.
- **Run hosted** or **Run detached**, to run the VM inside the app or in its own background process.
- **Settings** and **Delete**.

![VM window, display mode](images/caker-app/08-vm-window-display-mode.png)

### Display or terminal

Once the guest agent is running, a segmented control lets you switch between the VM's **display** and a **terminal**. The terminal is a real shell in the guest, opened through the agent: there is no SSH to configure and no IP address to look up.

![VM window, terminal mode](images/caker-app/09-vm-window-terminal-mode.png)

A VM running in a separate process, or on another Mac, is displayed over VNC, and can send your Mac's clipboard to the guest.

### Changing a VM's settings

The **Settings** button opens a sheet with the same sections as the wizard: CPU count, memory, disk size, options, display size, forwarded ports, network attachments, directory sharing, extra disks and sockets.

![VM settings sheet](images/caker-app/10-vm-settings-sheet.png)

---

## Linux applications as Mac windows

A Linux VM does not have to live inside a display window. With **Seamless windows**, each window of a Linux application opens as its own native Mac window, next to your Mac's apps, with a title prefixed by the VM's name (`[my-vm] Terminal`). You can resize it, move it between Spaces, and type and scroll in it (mouse wheel and trackpad both work).

![Seamless windows](images/caker-app/23-seamless-windows.png)

Under the hood, a small Wayland compositor runs in the guest and sends every window's pixels to the Mac over the VM's vsock channel, then forwards your keyboard and mouse back. There is nothing to install in the guest: the compositor is built into Caker's guest agent.

### Turning it on

- In the creation wizard, switch on **Seamless windows** in the **Options** step (Linux images only).
- For an existing VM, first make sure it runs a recent Caker agent (use **Update agent** in the VM window): an older agent ignores the seamless flags. Then switch it on in the VM's **Settings** sheet. The agent service in the guest is updated the next time you start the VM.

![Seamless settings toggle](images/caker-app/24-seamless-settings-toggle.png)

Then start applications from the terminal tab of the VM window, or with `cakectl`:

```bash
cakectl exec my-vm foot
cakectl sh my-vm          # then type: gnome-terminal
```

The command runs in the guest as the VM's own user, and its window shows up on your Mac. Keys travel by position, so the guest's keyboard layout is set to your Mac's.

### Starting applications from a list, and Dock-ready launchers

You do not have to remember program names. A running seamless Linux VM gets an **Applications** button in the VM window's toolbar. It opens a popover listing the guest's installed applications (the `.desktop` entries), with their own icons and a search field. Click a row and the application starts, its window opening on your Mac.

![Applications popover](images/caker-app/25-applications-popover.png)

Each row also has a **create launcher** button (it appears when you point at the row). It is available for VMs run by the local service or by the app itself, not for VMs on a remote Mac (the app does not pass a remote server's address on to a launcher). It writes `~/Applications/<name> (<vm>).app`, a small app you can double-click, put in the Dock or find with Spotlight. Opening it starts the VM if needed, waits for its agent, and runs the application. The launcher takes the application's icon from the guest, so Firefox looks like Firefox in your Dock. Terminal programs such as htop or vim, which have no window of their own, are run inside the guest's terminal emulator.

The same thing from the command line:

```bash
cakectl app list my-vm                          # the guest's applications
cakectl app run my-vm firefox --start --wait 120 # start the VM if needed, then the app
cakectl app create-launcher my-vm firefox       # the .app in ~/Applications
```

An application can be named by its desktop id, its display name, or the last word of its id (`firefox`); an ambiguous name is an error rather than a guess.

### Copy and paste, and X11 applications

The clipboard works both ways. Text, images and PDF copied in the guest land on your Mac's pasteboard, and what you copy on the Mac is available to paste in the guest, so Cmd+C and Cmd+V behave as in any Mac app (Command is sent to the guest as Control). Images are the practical case: copy a screenshot on the Mac and paste it into GIMP running in the VM. Items such as password-manager entries that mark themselves as private are never sent to the guest. This needs a recent Caker agent in the guest (**Update agent**): text works from agent v1.0.326, and other types from v1.0.332.

Applications that only speak X11 work too. GIMP 2.10, for instance, has no Wayland support, and its windows now show up like any other (an XWayland server is started in the guest on demand, and the agent installs the package when it is missing).

### Several users, and a VM somewhere else

Each user of the guest can have windows: run `cakectl exec --user bob my-vm foot` and Bob's compositor is started and his windows appear, titled `[my-vm] bob: foot`. The windows of a VM that runs under a `caked` service, even on another Mac, reach the app through the same connection as everything else, so seamless windows work in all of the app's connection modes.

Only one process shows a VM's windows at a time. If Caker.app is showing them, a `cakectl exec` in a terminal waits and shows them as soon as the app lets go, instead of failing. It only waits while its command is running: if the command ends first, it exits without taking the windows over. To keep a listener that takes them over whenever they are free, run `cakectl seamless my-vm`.

![GIMP with a pasted image](images/caker-app/26-gimp-with-a-pasted-image.png)

### What it does not do yet

No drag and drop and no file copy-paste between the guest and your Mac (only text, images and PDF go through the clipboard), no accelerated 3D (Virtualization.framework gives Linux guests no GPU), and no input methods for composing text. The pointer an X11 application draws itself is not forwarded, and X11 windows look softer on a Retina display. Seamless windows are for Linux guests only.

---

## Recording an installation as a template

If you need to automate an installer Caker has no template for, you can record one instead of writing it. On a running VM, click **Record** in the toolbar and go through the installer yourself. Caker saves your clicks and keystrokes as a template file (`.packerlite.yaml`) that the unattended installation can replay.

While recording, a **text recognition** toggle highlights every piece of text Caker can read on the VM's screen. With it on, a left click on a highlighted word is recorded as "click on this text", and a right click as "wait for this text to appear", rather than as screen coordinates. That makes the template work even when a screen appears at a different moment or position. A **Reset** button starts over, and for macOS guests a **VoiceOver** button records the accessibility shortcut that some Setup Assistant screens rely on.

![Recording with text recognition on](images/caker-app/11-recording-with-text-recognition-on.png)

---

## Images and templates

**Cloud images** lists simplestreams servers, such as Ubuntu's. Selecting one shows the images it publishes, and **New Virtual Machine…** opens the wizard with that image already selected. The **+** button adds another server by URL.

![Cloud images](images/caker-app/12-cloud-images.png)

**Image cache** lists the images you have already downloaded: cloud images, ISOs, macOS restore images and OCI images. The **+** button creates a VM from the selected image without downloading it again, and **Delete** frees the disk space.

![Image cache](images/caker-app/13-image-cache.png)

**My templates** lists the templates you created with **Create template**. From a template you can create a new VM or clone the template.

---

## Networks

Every VM gets a NAT interface by default. The **Networks** view lists the other networks available to VMs, and lets you create a **shared** network (VMs reach each other and the internet) or a **host** network (VMs reach your Mac and each other, but not the internet). For each one, you can set the DHCP range, netmask and lease time, and see how many VMs use it. **Start network** and **Stop network** are in the detail pane.

![Networks](images/caker-app/14-networks.png)

The interface used for **bridged** networking (a VM directly on your physical network) is chosen in **Settings → Advanced**.

---

## Compose: several VMs from one file

The **Compose** view manages groups of VMs described in a `compose.yml`, in the same format as Docker Compose. Each service runs as a full VM, and Caker adds fields for what a VM needs: disk size, packages to install, files to write and commands to run on first boot.

The **+** button opens the **Compose editor**, seeded with a working example: a MariaDB server and a phpMyAdmin web front end, in two VMs. The editor checks the YAML as you type and shows **Parses OK** or the error. **Add service** inserts a new service block for you, and **Save & Start** builds and starts the services in dependency order.

![Compose editor](images/caker-app/15-compose-editor.png)

The project then appears in the list, with a count of running services ("2/2 running"). Its detail pane shows each service's status and image.

![Compose project detail](images/caker-app/16-compose-project-detail.png)

You don't have to start from a blank file. The toolbar's **Library** button opens a catalog of ready-to-use templates for what developers set up most often: a Docker host, a single-node k3s cluster, PostgreSQL, Redis, RabbitMQ, MariaDB with phpMyAdmin, LAMP and LEMP stacks, Node.js with Redis, Flask with PostgreSQL, a plain Ubuntu dev box, and a few self-hosted apps: Gitea, Nextcloud, Vaultwarden behind a Caddy HTTPS proxy, and a Garage S3 object store. Search or filter by category, read the YAML in the preview, then **Use template** opens it in the Compose editor, or **Save as…** writes it to a file. **Sync** refreshes the catalog from the Caker repository on GitHub; until then the copy bundled with the app is used. From a terminal, `cakectl compose library list`, `show` and `clone` do the same.

Templates that serve something forward their ports to your Mac, so the stack is reachable on `localhost` right away: PostgreSQL on 5432, the k3s API on 6443, a web stack on 8080. The Docker host template goes one step further and forwards the guest's Docker socket to `~/.docker/run/docker.sock`, so pointing `DOCKER_HOST` at it is enough for the `docker` command on your Mac to drive the engine inside the VM. Read a template before starting it: it installs packages and runs commands in the new VMs.

Services can reach each other by name: in the example, phpMyAdmin connects to `mariadb.myapp.compose.internal`. Any running VM, Compose or not, can be reached as `<vm-name>.compose.internal`. The domain can be changed in **Settings → Advanced**.

---

## Importing VMs from other apps

The **Import** menu brings in VMs from **Multipass**, **VMware**, **Tart**, **UTM** and **VirtualBuddy**. For Tart, UTM and VirtualBuddy, you can reference the existing disk instead of copying it.

![Import dialog](images/caker-app/17-import-dialog.png)

---

## Three ways to run VMs

Caker.app can work in three modes:

1. **Inside the app.** With no daemon installed, VMs run inside Caker.app itself. Nothing else is required.
2. **With a local daemon.** The **Service** menu installs `caked` as a background service, and starts or stops it. VMs then keep running when you quit the app, and are available from `cakectl` too.
3. **Connected to another Mac.** **Service → Connect to remote** opens a browser that lists the `caked` servers it finds on your local network (they announce themselves with Bonjour). You can also enter a server's address, port and optional password. The app then manages that Mac's VMs as if they were local, and the **Tasks** view shows the builds running there, which you can cancel.

![Service browser](images/caker-app/18-service-browser.png)

![Tasks](images/caker-app/19-tasks.png)

### Signing in with a client certificate

A server can also be reached with a **client certificate** instead of a password. On the server, `caked auth create my-mac` (or `cakectl auth create my-mac`, which goes through the running service) issues a certificate signed by the server's own CA. When iCloud is available it leaves it there as `my-mac-<fingerprint>.cakerauth`, an encrypted bundle protected by a pairing code that the command prints once. The file name carries the certificate's fingerprint, so two servers that issue the same name never overwrite each other in iCloud.

In Caker.app, the **Connect to a server…** sheet and the password prompt of a server found on the network have a **Client certificate** section:

- **Import Files…** takes the PEM files in any number and any order (the CA, the certificate and the key) and sorts them out.
- **Import from iCloud…** lists the bundles `caked auth create` left in iCloud, the one made for this server first. Pick one, type its pairing code, and optionally tick **Delete the bundle from iCloud after use** (off by default; the bundle is deleted once the certificate is saved, not before).

Caker checks the files before connecting: the key must match the certificate, the certificate must come from the CA, and its dates are shown (green, orange when it expires within a few weeks, red once expired). The certificate is saved for that server address only, so each server can have its own, and **Connect** becomes available as soon as the certificate is usable, with or without a password. The server's context menu in the list has **Client Certificate…** to change it later.

> 📸 **Screenshot 27 — Client certificate section.** *The password prompt of a discovered server with the "Client certificate" section showing an imported certificate (green dot, "Valid until …", "Will be saved when you connect"), the Import Files… and Import from iCloud… buttons, and the Connect button enabled.*

> 📸 **Screenshot 28 — iCloud certificates sheet.** *The "iCloud certificates" sheet with two bundles listed (one tagged "This service"), the pairing code field, the "Delete the bundle from iCloud after use" checkbox unchecked, and the Refresh, Cancel and Use buttons.*

---

## The menu bar

Caker also has a menu bar icon. Its menu lists every VM, with its own Start, Stop, Request stop, Suspend or Resume, Create template and Delete actions. It also lists your Compose projects (Open, Start, Stop), has a **New compose project…** item, and the same service controls as the Service menu. With the Dock icon hidden in Settings, Caker can run as a menu-bar-only app.

![Menu bar menu](images/caker-app/20-menu-bar-menu.png)

---

## Settings

The Settings window has three tabs.

- **Application**: light, dark or system appearance; Dock and menu bar icons; and **Install command-line tools**, which makes `caked` and `cakectl` available from Terminal.
- **Virtual machines**: whether VMs launch inside the app, whether closing a VM's window shuts it down, screenshots, sending the clipboard to VMs over VNC, and the restore method used for macOS installs.
- **Advanced**: the bridged network interface, the Compose DNS domain, the default VM for `cakectl sh`/`exec`, the service pass-phrase, moving all VMs and images to another folder or disk (**Relocate…**, direct-download edition only), and an AWS-style metadata service (`169.254.169.254`) for Linux guests.

![Settings, Advanced tab](images/caker-app/21-settings-advanced-tab.png)

---

## Caker on iPhone, iPad and Apple TV

The same VMs can be managed from an **iPhone or iPad**. The iOS app does not run VMs: it connects to a `caked` service on a Mac, over the same gRPC connection as `cakectl` and Caker.app. You find servers on your network through Bonjour or type an address, and the app supports the same three ways to sign in: no security on a trusted network, TLS with a password, or mutual TLS with a client certificate. Certificates arrive through the iCloud bundle described above (open it from the app, or import it from the server's settings), or from PEM files, and the app can renew and delete the certificates a server has issued.

Once connected, the app has the same sections as the Mac app's sidebar:

- **Virtual machines**: the list with live status and screenshots, and Start, Stop, Force stop, Suspend, Restart and Delete. A VM's page has a **console** (a live VNC view with a keyboard, which can resize the VM's display to your screen) and a **shell** in the guest through the agent.
- **Create a virtual machine**: from the catalog, from a URL, or from an image already in the **Image cache**, with a **+** button on each cache entry. The form applies the same checks as the command line, and uses the limits the server reports (a VM or network name that is too long for its Cake home, a socket path an App Store `caked` would refuse) so errors show before the build starts.
- **Compose**, with the template library, **Networks**, **Image cache** and **Tasks**.

![The iPhone app's server list](images/caker-app/29-ios-server-list.png)

*The server list: the connected server has a green shield, the other one a gray one, and caked services found on the network appear under Nearby.*

![The iPhone app's virtual machine list](images/caker-app/30-ios-vm-list.png)

*The VM list with live screenshots, OS icons, and the IP, CPU and memory of the running VM. The other VM is stopped.*

![The iPhone app's shell](images/caker-app/31-ios-shell.png)

*The shell on a running VM, with the key row (esc, ctrl, tab, arrows) above the keyboard.*

![Creating a VM from the image cache on an iPad](images/caker-app/32-ios-ipad-create-from-cache.png)

*On an iPad, the New Virtual Machine form with the Cached source selected and a cache entry chosen, opened from the + button of the Image cache list.*

The iPhone and iPad app is the same App Store product as the Mac edition: **[Caker on the App Store](https://apps.apple.com/us/app/caker/id6739181198)**.

### On the Apple TV

The same app also runs on **Apple TV** (tvOS 18 or later), with the same sections: virtual machines, Compose, networks and the image cache. It is driven with the remote. Rows are selected with a click, holding the click on a row offers what a swipe offers on iPhone (edit, remove, delete), and sheets take the whole screen.

![The Apple TV app's virtual machine list](images/caker-app/33-tvos-vm-list.png)

*The VM list on Apple TV, with the sections across the top and the focused VM highlighted.*

![A virtual machine's page on Apple TV](images/caker-app/34-tvos-vm-page.png)

*A VM's page: the last picture of its screen, the actions in one row, then the console, the shell and the agent.*

- **Console**: swipe on the remote to move the VM's pointer (slowly to be precise, fast to cross the screen), click to click, and use the arrows as arrow keys. **Play/Pause** opens a menu with closing the console, typing text, right and double click, Return, Escape, Tab, Delete, Ctrl-C, scrolling, Ctrl-Alt-Delete, fitting the VM's display to the TV, and reconnecting. A Bluetooth keyboard paired with the Apple TV types straight into the VM.
- **Shell**: a terminal in the guest, with a row of buttons under it for those without a keyboard: type a line with the on-screen keyboard, Return, Tab, Ctrl-C, Ctrl-D, Esc, the arrows and **History** to scroll back.
- **Client certificate**: an Apple TV has no file picker, iCloud Drive or AirDrop, so it receives the certificate over your local network instead. **Receive from a Computer or Phone…** shows an address; open it in a browser on the device that holds the `.cakerauth` file and choose the file, then type the pairing code on the TV. Only the encrypted bundle travels over the network, never the code.

![The console menu on Apple TV](images/caker-app/35-tvos-console.png)

*The console of a Linux VM with the Play/Pause menu open.*

![The shell on Apple TV](images/caker-app/36-tvos-shell.png)

*The shell on a running VM, with the row of buttons for the remote under it.*

A few things stay on iPhone and iPad: importing certificate files or a provisioning template, importing from iCloud, sharing the files of a new certificate, and the search fields.

The Apple TV version is not on the App Store yet: for now you build it from the source with Xcode, using the same `CakerMobile` scheme as the iPhone and iPad app.

---

## Direct download or App Store

Caker.app comes in two editions:

- **Direct download** from [GitHub Releases](https://github.com/Fred78290/caker/releases), with automatic updates.
- **App Store edition** ([Caker on the App Store](https://apps.apple.com/us/app/caker/id6739181198)), which runs in the macOS App Sandbox. A few features need privileges the sandbox does not allow: the Windows 11 installer, name resolution between VMs, the metadata service's `169.254.169.254` address, attaching physical disks, and resizing ASIF disks from the command line. The app lists them the first time it launches.

---

## Try it

- **Download and source code**: [github.com/Fred78290/caker](https://github.com/Fred78290/caker)
- **Mac, iPhone and iPad on the App Store**: [Caker on the App Store](https://apps.apple.com/us/app/caker/id6739181198)
- **Documentation**: [caker.aldunelabs.com](https://caker.aldunelabs.com)

Caker is open source, under the AGPL-3.0 license. If you try the app, I would like to hear what works for you and what is missing: issues and pull requests are welcome on GitHub.

---

*Tags: macOS, Windows, Virtualization, SwiftUI, Mac Apps, Developer Tools*
