#!/usr/bin/env bash
# The steps only you can do. Each one is skipped when it is already done.
#   setup.sh            all steps
#   setup.sh keys       SSH keys from GitHub, one by one
#   setup.sh password   OpenChamber password
#   setup.sh desktop    remote desktop user name and password
set -euo pipefail

state() { jq -r ".$1" /etc/homelab/state.json; }
title() { printf '\n== %s\n' "$1"; }
ask() { local answer; read -rp "$1 [y/N] " answer; [[ $answer =~ ^[Yy] ]]; }
homelab=$(dirname "$(readlink -f "$0")")/../homelab
agent=$(state agent)
agent_home=$(state agent_home)

# Reads a password twice without showing it. Sets $password.
read_password() {
  local again
  while true; do
    read -rsp "New password (at least 12 characters): " password; echo
    [ ${#password} -ge 12 ] || { echo "Too short."; continue; }
    read -rsp "Again: " again; echo
    [ "$password" = "$again" ] && return
    echo "They differ."
  done
}

keys() {
  title "SSH keys"
  local user file=$HOME/.ssh/authorized_keys answer installed added key found=0
  user=$(state github_user)
  [ -n "$user" ] || read -rp "GitHub user whose public keys may log in here, or Enter to skip: " user
  [ -n "$user" ] || return 0
  answer=$(curl -fsSL "https://api.github.com/users/$user/keys") || { echo "Could not read the keys of $user."; return 0; }
  install -d -m 700 "$HOME/.ssh"
  touch "$file"
  chmod 600 "$file"
  # Compare only the key itself: the same key may have options or a comment here.
  installed=$(grep -v '^#' "$file" | grep -oE 'AAAA[A-Za-z0-9+/=]+' || true)
  while read -r added key <&3; do
    [[ $key =~ ^[a-z0-9@.-]+\ (AAAA[A-Za-z0-9+/=]+)$ ]] || continue
    ! grep -qxF "${BASH_REMATCH[1]}" <<<"$installed" || continue
    [ "$found" = 1 ] || echo "Whoever has the private key of one you allow gets full access to this machine."
    found=1
    printf '\nAdded to GitHub on %s: %s\n  %s\n' "$added" "$(ssh-keygen -lf - <<<"$key" | awk '{print $2}')" "$key"
    if ask "Allow this key to log in?"; then
      [ ! -s "$file" ] || [ -z "$(tail -c1 "$file")" ] || echo >>"$file"
      printf '%s\n' "$key" >>"$file"
      keys_added=1
    fi
  done 3< <(jq -r '.[] | "\(.created_at // "unknown" | .[:10]) \(.key)"' <<<"$answer")
  if [ "$found" = 0 ]; then
    echo "No new keys: $user has none on GitHub, or all are installed."
  else
    printf '\nRemove keys you do not recognise at https://github.com/settings/keys\n'
    [ "$keys_added" = 0 ] || echo "Password login stays on until you have logged in with a key."
  fi
}

# Files of the agent account are written as that account: root would follow a
# link an agent put there.
as_agent() { sudo -H -u "$agent" env XDG_RUNTIME_DIR="/run/user/$(state agent_uid)" "$@"; }

password() {
  title "OpenChamber password"
  read_password
  # Through a pipe: never in process arguments, logs or git.
  # shellcheck disable=SC2016  # the agent account's shell expands these
  printf '%s' "$password" | as_agent sh -c '
    umask 077 && mkdir -p "$HOME/.config/homelab" && cat >"$HOME/.config/homelab/openchamber-password"'
  as_agent systemctl --user restart openchamber
  echo "Saved. OpenChamber is starting."
}

tailscale_login() {
  title "Tailscale"
  if tailscale status >/dev/null 2>&1; then
    echo "Signed in."
    return
  fi
  echo "Open the link below on any device and sign in."
  sudo tailscale up --operator="$USER"
}

desktop() {
  title "Remote desktop"
  local name stand_in dir=/var/lib/gnome-remote-desktop/.local/share/gnome-remote-desktop
  if [ ! -x /usr/sbin/gdm3 ]; then
    echo "GNOME is not installed, so there is no desktop to share."
    return
  fi
  echo "This password opens the login screen. After it you log in with your own account."
  read -rp "User name for the remote desktop: " name
  [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Use only letters, digits, dot, dash, underscore."; return 1; }
  read_password
  if [[ $password =~ [\'\"\\] ]]; then
    echo "Don't use quotes or backslashes."
    return 1
  fi
  if grep -q 'VERSION_ID="24.04"' /etc/os-release; then
    # This version takes the password only as an argument, which every account
    # could see. So give it a random stand-in, then replace that in its file.
    stand_in=$(openssl rand -hex 16)
    sudo grdctl --system rdp set-credentials "$name" "$stand_in"
    if ! printf '%s' "$password" | sudo -u gnome-remote-desktop python3 -I -c '
import pathlib, sys
file, stand_in = pathlib.Path(sys.argv[1]), sys.argv[2]
text = file.read_text()
if stand_in not in text:
    sys.exit(1)
file.write_text(text.replace(stand_in, sys.stdin.read()))' "$dir/credentials.ini" "$stand_in"; then
      sudo grdctl --system rdp clear-credentials
      sudo systemctl restart gnome-remote-desktop
      echo "Could not save it, so remote desktop has no password now and refuses connections." >&2
      echo "Set it at the PC: Settings, System, Remote Desktop, Remote Login." >&2
      return 1
    fi
  else
    printf '%s\n%s\n' "$name" "$password" | sudo grdctl --system rdp set-credentials >/dev/null
  fi
  sudo systemctl restart gnome-remote-desktop
  echo "Saved."
}

keys_added=0
case ${1:-all} in
  keys) keys ;;
  password) password ;;
  desktop) desktop ;;
  all)
    keys
    tailscale_login
    if ! as_agent test -s "$agent_home/.config/homelab/openchamber-password" || ask "Change the OpenChamber password?"; then
      password
    fi
    if [ -x /usr/sbin/gdm3 ] && ask "Set the remote desktop password now?"; then desktop; fi
    ;;
esac

if [ "$keys_added" = 1 ] || [ "${1:-all}" = all ]; then
  "$homelab" apply
fi
if [ "${1:-all}" = all ]; then "$homelab" check --quick || true; fi
