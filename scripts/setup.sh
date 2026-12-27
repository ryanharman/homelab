#!/usr/bin/env bash
# The steps only you can do. Each one is skipped when it is already done.
#   setup.sh            all steps
#   setup.sh keys       SSH keys from GitHub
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
  local user file=$HOME/.ssh/authorized_keys new key added
  user=$(state github_user)
  added=$(curl -fsSL "https://api.github.com/users/$user/keys")
  new=$(jq -r '.[].key' <<<"$added")
  ssh-keygen -lf - <<<"$new" >/dev/null || { echo "GitHub has no usable keys for $user."; return; }
  install -d -m 700 "$HOME/.ssh"
  touch "$file"
  chmod 600 "$file"
  new=$(grep -vxFf "$file" <<<"$new" || true)
  if [ -z "$new" ]; then
    echo "All GitHub keys of $user are installed."
    return
  fi
  echo "Public keys of GitHub user $user that can't log in here yet:"
  while read -r key; do
    printf '  added to GitHub on %s: %s\n    %s\n' \
      "$(jq -r --arg key "$key" '.[] | select(.key == $key) | .created_at // "an unknown date" | .[:10]' <<<"$added")" \
      "$(ssh-keygen -lf - <<<"$key" | awk '{print $2}')" "$key"
  done <<<"$new"
  echo "Whoever has a matching private key gets full access to this machine."
  echo "If you don't recognise one, answer no and remove it at https://github.com/settings/keys"
  if ask "Allow these keys to log in?"; then
    [ ! -s "$file" ] || [ -z "$(tail -c1 "$file")" ] || echo >>"$file"
    printf '%s\n' "$new" >>"$file"
    keys_added=1
    echo "Added. Password login stays on until you have logged in with a key."
  fi
}

password() {
  title "OpenChamber password"
  read_password
  # Through a pipe: never in process arguments, logs or git.
  printf '%s' "$password" | sudo install -m 600 -o "$agent" -g "$agent" \
    /dev/stdin "$agent_home/.config/homelab/openchamber-password"
  sudo systemctl --user --machine="$agent@" restart openchamber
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
  local name dir=/var/lib/gnome-remote-desktop/.local/share/gnome-remote-desktop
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
    # could see. So give it a stand-in, then replace that in its settings file.
    sudo grdctl --system rdp set-credentials "$name" stand-in-password
    printf '%s' "$password" | sudo python3 -c '
import pathlib, sys
file = pathlib.Path(sys.argv[1])
text = file.read_text()
if "stand-in-password" not in text:
    sys.exit("Could not save it. Set it on the screen: Settings, System, Remote Desktop, Remote Login.")
file.write_text(text.replace("stand-in-password", sys.stdin.read()))' "$dir/credentials.ini"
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
    if ! sudo test -s "$agent_home/.config/homelab/openchamber-password" || ask "Change the OpenChamber password?"; then
      password
    fi
    if [ -x /usr/sbin/gdm3 ] && ask "Set the remote desktop password now?"; then desktop; fi
    ;;
esac

if [ "$keys_added" = 1 ] || [ "${1:-all}" = all ]; then
  "$homelab" apply
fi
if [ "${1:-all}" = all ]; then "$homelab" check --quick || true; fi
