# Minecraft

A private Java server. Players connect to this server's Tailscale name, port 25565,
so friends need access through Tailscale (share the machine with them). First limit what they can reach:
see "What Tailscale devices can reach" in the main README.

1. Add `minecraft` to `services_enabled` in `settings.local.yml`, then run `homelab apply`.
2. Run `homelab edit minecraft` to accept the EULA and list the players.

It uses about 3 GB of memory (`MEMORY`) plus some overhead while running.
Console: `homelab compose minecraft attach minecraft` (leave with Ctrl-P, Ctrl-Q).
