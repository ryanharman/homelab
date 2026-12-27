# Pi-hole

Blocks ads and trackers for every device that uses it as DNS server.

1. Give this server a fixed address in your router.
2. Add `pihole` to `services_enabled` in `settings.local.yml`, then run `homelab apply`.
3. Run `homelab edit pihole` and set `LISTEN_IP` to that address. `WEB_PASSWORD` is already
   generated there.
4. Set the address as DNS server in your router.

Web page: `https://<this server's Tailscale name>:8443/admin`.
While this server is off, devices that only know this DNS server can't look up names.
