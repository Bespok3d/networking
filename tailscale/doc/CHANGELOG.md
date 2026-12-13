# Changelog

## 0.1.4 (2026-12-09)

Set the printer's Tailscale hostname and optionally enable Tailscale SSH or HTTPS from the
Config tab. With app 0.7.8 or later, the hostname starts from the printer's name in the app,
like `unu1-printer` for a printer called unU1, and the field shows the final name as soon as you
leave it; an older app shows `bespok3d-printer` and passes what you type as entered. HTTPS uses
Tailscale Serve to publish the printer's web UI and Moonraker API on the tailnet.

Your auth key is better protected on the printer. It is no longer visible in the list of running
programs while Tailscale joins, and a mistyped key is no longer written into the log. With app 0.7.8
or later the Config tab hides the key as you type it.

## 0.1.3 (2026-10-27)

Tailscale now comes back after a reboot even when the Wi-Fi is slow to connect. Before, the printer
could stay off your tailnet until you restarted Tailscale by hand. A printer that has joined before
now waits and connects on its own once the network is up. If the very first join fails, Tailscale
still stops, as before. Thanks to olavgm.

## 0.1.2 (2026-08-16)

Tailscale is now a stable plugin. Before, it only showed up in the store if you had set your
plugin channel to testing; now it shows for everyone. Nothing about the plugin itself changed.

## 0.1.1 (2026-07-05)

Fluidd and Mainsail now load over the tailnet without a login prompt. The plugin adds Tailscale's
`100.64.0.0/10` range to Moonraker's trusted list additively (a small include that re-declares
`[authorization] trusted_clients` with the stock list plus the tailnet range, leaving `cors_domains`
and everything else untouched); uninstalling removes it and restores the stock list.

You can change the auth key from the Config tab without reinstalling: the new key is read from a
rendered file on the next start, so applying a new `TS_AUTHKEY` re-joins with it.

Docs: the setup steps now walk a brand-new Tailscale account past the "add a device" onboarding
screen to the actual keys page, and explain that a reusable key can be shared across several printers.

Kernel `tailscale0` now works end to end on the U1 (the earlier `TUNSETIFF` failure was a
wrong-commit `tun.ko`, fixed in the `tun-module` base). Re-verification of THIS release on junior is
pending (AWAITING-LUCIO); it ships in the `experiment` channel.

## 0.1.0 (2026-07-05)

Initial release. `tailscaled` + `tailscale` (upstream 1.98.8, official static arm64 build,
SHA-pinned) as a managed service on top of `tun-module`; `ts-run` wrapper starts `tailscaled` over
a real kernel `tailscale0` interface and joins the tailnet with the configured `TS_AUTHKEY`.

**Device-verified install/uninstall on junior (2026-07-05), join blocked by a real kernel finding.**
Installed through the real daemon API (`tun-module` then `tailscale`, since fresh-install `require`
enforcement is not yet automatic; see the daemon-mechanism gap the ZeroTier plugin already logged).
`tailscaled` failed to bring up its `tailscale0` kernel TUN interface
(`tstun.New("tailscale0"): invalid argument`), reproduced twice with a kernel
`WARNING: ... at net/ethtool/common.c:534 ethtool_check_ops+0x18/0x30` at the moment of the
failing `TUNSETIFF` ioctl, even though `tun-module` loaded `tun.ko` cleanly and `/dev/net/tun`
existed with correct permissions. `tailscaled --tun=userspace-networking` was confirmed working on
the same hardware in the same session, so a userspace fallback is real and available. `ts-run`'s
own bounded readiness wait and cleanup handling worked correctly under this failure: no orphaned
processes, the service ended in a clean `stopped` state, and Klipper/Moonraker were never
interrupted. Uninstall (`tailscale` then `tun-module`) left the printer in its original clean
state. Channel stays `experiment`: this is NOT a passing device-verify, it is a real, reproduced
blocker on the kernel-tun path.
