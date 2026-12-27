# homelab

> **Not ready to run on a real PC yet.** A review found ways for the agent account to become root.
> The fixes are in progress; until this note is gone, use it only on a machine you can throw away.

Turns a PC with Ubuntu into a development server that coding agents work on, and a home server.
You reach it from a Mac or phone over SSH, as a full remote desktop, and through
[OpenChamber](https://github.com/openchamber/openchamber) in a browser. Nothing is open to the internet.

Works with Ubuntu 24.04 and 26.04, on x86-64 (also older processors without AVX2) and arm64.

## Set up the PC

### 1. At the PC's own keyboard and screen

1. Switch it on, log in, and connect it to your network. A cable is best for a server.
2. Open a terminal (Ctrl+Alt+T) and install the SSH server. This is safe if it is already there:

   ```bash
   sudo apt update && sudo apt install -y openssh-server
   whoami; hostname -I
   ```

3. Note the user name and the first address it prints.
4. On the Mac, in Terminal, log in with your PC password: `ssh USER@ADDRESS`.
   If it can't connect, run `sudo ufw allow ssh` on the PC and try again.

From here on you can work from the Mac.

### 2. Run the setup

Read the script first if you like. It is short, and it changes nothing until its checks pass:

```bash
curl -fsSL https://raw.githubusercontent.com/ryanharman/homelab/main/bootstrap.sh | less
```

Then run it on the PC, as your own user:

```bash
curl -fsSL https://raw.githubusercontent.com/ryanharman/homelab/main/bootstrap.sh | bash
```

It asks for your password (sudo) and downloads this repository to `~/homelab`. The installation
needs no further answers. If the connection drops, run the same command again.

### 3. Answer its questions

At the end it walks you through the steps only you can do. `homelab setup` repeats them any time.

1. **SSH keys.** It shows the public keys of your GitHub user and asks before adding them.
2. **Tailscale.** It shows a link. Open it on any device and sign in.
3. **OpenChamber password.** At least 12 characters.
4. **Remote desktop password**, if GNOME is installed.

Tailscale may show one more link, to allow HTTPS for your network. Open it, then run `homelab apply`.
HTTPS certificates are listed publicly, so this machine's Tailscale name becomes public (not its content).

### 4. Finish

1. Install Tailscale on the Mac and phone and sign in to the same account.
2. In the [Tailscale admin page](https://login.tailscale.com/admin/machines), turn off key expiry
   for the server. Otherwise it disconnects after some months.
3. Log in from the Mac with your key: `ssh USER@SERVER`, with the server's Tailscale name. Then run
   `homelab apply`. It turns off password login, now that a key is known to work.
4. As the agent account (`ssh agent@SERVER`), sign in to the tools: `claude`, `opencode auth login`,
   `gh auth login`. Set your git name and email there too.
5. Restart once (`sudo reboot`), then run `homelab check`. It lists what works and what still needs you.

## Which account to use

| For | Account |
|---|---|
| Setup, updates, services, backups, installing system software | yours, which has sudo |
| Remote desktop | yours |
| OpenChamber, coding agents, project checkouts (`~/repos`) | `agent` |
| SSH to work on projects | `ssh agent@SERVER` |
| SSH to manage the server | `ssh USER@SERVER` |

`agent` has no sudo, no password, and its own Docker without root rights. So an agent that goes wrong
can damage its own files, but not read the services' secrets or change the system. It can read
everything in its own home folder, including the logins you give it there. Give those only the access
they need.

**When an agent needs system software**, install it from your account: `sudo apt install PACKAGE`.
Add it to `extra_packages` in `settings.local.yml` too, so a rebuilt server has it.
Compilers and runtimes such as Go or Python belong in the project's `mise.toml` and need no sudo.

## Every day

```bash
homelab check     # what works, and what needs you
homelab update    # latest setup and software; restarts OpenChamber if it changed
homelab plan      # what apply would change
homelab apply     # make the machine match the settings
```

`homelab help` lists the rest. Ubuntu's security updates install themselves; everything else waits for
`homelab update`.

**Settings** are in [settings.yml](settings.yml), with comments. To change one, put only that line in
`settings.local.yml` (`cp settings.local.example.yml settings.local.yml`) and run `homelab apply`.
Git ignores that file. This repository is public, so real names, addresses and passwords never go in it.

## Connect

**OpenChamber:** `https://SERVER.YOUR-TAILNET.ts.net` on any device signed in to your Tailscale. In the
phone's browser, "Add to Home Screen" makes it an app.

**Remote desktop** (GNOME, over Tailscale only), from a Mac:

1. Install Windows App from the App Store and add a PC with the server's Tailscale name.
2. Connect with the remote desktop user name and password you chose. Then the normal login screen appears.
3. If it stops with error 0x207, export the connection to a `.rdp` file, add the line
   `use redirection server name:i:1` to it with a text editor, and import it again.

Log out of a session at the PC's own screen before you connect.

**Mullvad:** don't install it on the server. It and Tailscale get in each other's way.

## Add a home service

Create the folder `services/NAME/` with three files, add `NAME` to `services_enabled` in
`settings.local.yml`, and run `homelab apply`. Example, `services/whoami/`:

`compose.yaml`
```yaml
x-homelab:
  backup: none            # or a list of folders under ${DATA}, such as [data]
  share:                  # optional: reachable from your Tailscale devices
    - { https: 8444, port: 8081 }   # https://SERVER.YOUR-TAILNET.ts.net:8444

services:
  whoami:
    image: traefik/whoami:v1.12.0@sha256:c4717a8d1f0134a7444e24f881160e033991f23027c6c5a9a3f8fd22e70d1d44
    restart: unless-stopped
    ports:
      - 127.0.0.1:8081:80
    environment:
      WHOAMI_NAME: ${NAME}
```

`settings.example.env`
```
NAME=hello
```

`README.md`: what it is and how to use it.

- In `settings.example.env`, `=change-me` marks a value only you know, and `=generate` creates a random
  password. The real file is in `/etc/homelab/secrets/`, readable by root only. Change it with
  `homelab edit NAME`.
- Keep data in `${DATA}/...`. That is `/srv/homelab/NAME`, outside this repository.
- Find an image's digest with `docker buildx imagetools inspect IMAGE:TAG`, and check that it lists
  your processor (`linux/amd64` for most PCs).
- Remove `NAME` from `services_enabled` and apply to stop it. Its data stays.

**Ports:** publish on `127.0.0.1` only. Docker bypasses the firewall, so a plain `8081:80` in Docker's
default settings would be open to the whole network. Here Docker defaults to loopback, and `apply`
refuses a service that publishes wider without listing the port in `lan_ports`.

Included, off by default: [minecraft](services/minecraft/README.md), [pihole](services/pihole/README.md).

## Backups

Off until you choose where they go. To turn them on, set `backup_repository` in `settings.local.yml` (a
folder on another disk, or S3-style storage), then:

```bash
homelab apply && homelab backup setup && homelab backup run
```

`setup` creates the backup password and shows it once. **Save it in your password manager**: a backup
can't be opened without it. After that, a daily run backs up the settings, the secrets, the agent
account's work and what each service lists. It then restores the settings and secrets to a temporary
folder and compares them. `homelab backup test` does that for everything.

**Rebuild on a new disk:** set up Ubuntu as above, set the same `backup_repository`, run
`homelab apply`, then `homelab backup restore` with the saved password, then `homelab apply`.
Git alone is not enough for a rebuild: it holds no secrets and no data.

## Memory

A compressed area in memory (zram) and a swap file give some room. If memory still runs out, `earlyoom`
stops the single largest process, usually a build or test run that got out of hand, before the machine
freezes. SSH, Tailscale and the OpenChamber service keep running.

## Dotfiles

Off by default (`enable_dotfiles`). It clones `dotfiles_repo` into the agent account and links only what
`dotfiles_links` lists. Not everything made for a Mac works here: a `.zshrc` that needs Homebrew, or an SSH config with
`UseKeychain`. The latter stops SSH from working unless its first line is `IgnoreUnknown UseKeychain`.

## Change this repository

`site.yml` runs one role per topic from `roles/`. `homelab` and `scripts/` hold the commands. Each home
service is a folder in `services/`.

```bash
git config core.hooksPath .githooks   # once per clone: check each commit for secrets
scripts/lint.sh                       # all checks that need no server
```

GitHub runs the same checks, and sets up fresh Ubuntu 24.04 and 26.04 machines twice to prove that a
second run changes nothing. Never add a runner on the home server: this repository is public, so
strangers could run code on it.

[renovate.json](renovate.json) proposes image updates a week after their release, once you turn on
[Renovate](https://github.com/apps/renovate). Nothing merges by itself.

**Later, if needed:** messages when something fails plus an outside check that the server is alive,
database dumps with a restore comparison, a full rebuild drill, an uptime monitor, a reverse proxy with
an own domain.
