# DivUI

> [!WARNING]
> **DivUI is withdrawn. Please do not install it.**
> The current version changes things that belong to Diversion: it edits the dnsmasq settings Diversion generates (including removing Diversion's query logging), writes to Diversion's list files directly, and drives Diversion's own web UI backend. That was wrong, and the "works alongside Diversion" claim was not accurate. The installer has been disabled while DivUI is reworked so it no longer touches anything Diversion owns.
>
> **Already installed?** Remove it with `sh /jffs/addons/divui/divui.sh uninstall`, then run `service restart_dnsmasq` (or reboot) so Diversion's own settings are back as Diversion set them.
>
> Apologies to thelonelycoder and Diversion users for the trouble.


**A full web interface for the [Diversion](https://diversion.ch) ad blocker on Asus routers running Asuswrt-Merlin.**

DivUI adds its own page to the router's web interface (under **Tools → DivUI**), so you can run Diversion and manage your family's internet from a browser or phone instead of the SSH menu.

> DivUI is an independent community project. It is not made by or affiliated with the authors of Diversion, amtm, Asuswrt-Merlin or Asus.

> **Built with AI assistance:** DivUI was written largely with an AI assistant (Claude), directed and tested by the maintainer on a real router over many iterations. The code is plain shell and JavaScript, all of it in this repository for anyone to review. The maintainer stands behind it, keeps it updated, and fixes reported bugs. Please report problems in the Issues tab or on the SNBForums thread.

<p align="center"><img src="docs/screenshots/dashboard.png" alt="DivUI dashboard: protection status, family cards and blocked counters" width="600"></p>

## Screenshots

| Dashboard | Family: people, bedtime and focus time |
|---|---|
| <img src="docs/screenshots/dashboard.png" alt="Dashboard" width="380"> | <img src="docs/screenshots/family.png" alt="Devices and people" width="380"> |
| **Block whole services** | **Update from GitHub** |
| <img src="docs/screenshots/services.png" alt="Services" width="380"> | <img src="docs/screenshots/update.png" alt="Backup and update" width="380"> |

*Screenshots use a demo setup with made-up names and devices.*

## What it does

**Overview**
- Status at a glance: protected / paused, blocked today, this month and yesterday
- A card per family member: online devices, bedtime or focus time now, and one-tap **Turn internet off**, **+30 min** and **Turn internet back on**
- Pause ad blocking from 10 minutes up to 24 hours, or until 7:00 AM
- "Is it blocked?" tester with one-click Allow / Block

**Family**
- Devices list with names (router client list, network map, built-in maker table) and your own names
- People: group each child's devices and give them a rule (Normal, Strict, or No ad blocking)
- Strict profile: block categories (adult, gambling, VPN/proxy, social media, gaming, streaming and more) plus Safe Search
- Bedtime per person (internet off at set times, with extra-time buttons)
- Focus time per person (homework time: distractions blocked)
- Pause blocking on one device only
- Safe Search for Google, YouTube, Bing and DuckDuckGo
- Schedules that block chosen services at set times

**Blocking**
- Block whole services (TikTok, Snapchat, Fortnite, …) with one switch
- Extra block lists, allowlist, denylist and wildcard lists
- Force every device to use the router's DNS and block encrypted DNS (DoT/DoH) so the rules can't be bypassed

**Insights**
- Per-device stats and top blocked sites
- Weekly report per person (optionally by email through amtm)
- Live query log (only while you turn it on)

**System**
- Health checks and self-tests, alerts, and optional email alerts via amtm
- Diversion's own menu functions (update lists, settings) and a Diversion update check
- Backups to the USB drive, restore, and automatic undo if a change stops DNS from working
- Update DivUI from the page itself

## Requirements

| | |
|---|---|
| Router | Asus router running **Asuswrt-Merlin** with add-on page support |
| Ad blocker | **Diversion**, installed from **amtm** |
| Storage | USB drive with **Entware** (Diversion needs it anyway) |
| Setting | **Administration → System → Enable JFFS custom scripts and configs** = Yes |

### Will it work on my router?

- **Tested on:** RT-AC87U, Asuswrt-Merlin 384.13_10, Diversion 6.1.2.
- **Should work on:** other Asus routers running Asuswrt-Merlin with Diversion (384.x, 386.x, 388.x). These are not tested yet. Please open an issue with your model and firmware, whether it works or not.
- **Will not work on:** stock Asus firmware, or other brands and firmware (OpenWrt, DD-WRT, Pi-hole, AdGuard Home and so on). DivUI depends on Merlin's add-on pages and on Diversion.

DivUI is written for the old busybox shell found on older Merlin routers, so it should also run on newer ones.

## Install

**The installer is currently disabled (see the warning at the top).**

Log in to the router over SSH and run:

```sh
curl -fsL https://raw.githubusercontent.com/DivTeam2/DivUI/main/divui-install.sh -o /tmp/divui-install.sh && sh /tmp/divui-install.sh
```

The installer shows a disclaimer and asks you to confirm (add `-y` to skip the question). Then open the router's web page and go to **Tools → DivUI** (refresh the page once if the tab doesn't show yet).

**Update:** in DivUI open **System → Backup & update → Option 1: update from GitHub**, press **Check for updates**, then **Install**. The router downloads the newest `divui-install.sh` from this repository by itself. If the router can't reach GitHub, download `divui-install.sh` and use **Option 2: upload installer file**, or run the install command above again.

**Uninstall:**

```sh
sh /jffs/addons/divui/divui.sh uninstall
```

This removes DivUI's page, hooks and rules. Diversion itself is not touched.

## Where things are kept

| Path | What |
|---|---|
| `/jffs/addons/divui/` | DivUI script, settings, people, device rules |
| `/opt/share/divui/` (USB) | Stats, reports, backups |
| `/www/ext/divui/` | The page's data files (in RAM, rebuilt at boot) |

## Building from source

The installer is one shell file built from the files in `src/`:

```sh
cd src
sh build.sh                                  # full installer -> divui-install.sh
LITE=1 OUT=divui-update-X.sh sh build.sh     # smaller update (skips unchanged data files)
```

| File | What |
|---|---|
| `src/divui.sh` | Router-side script (busybox `sh`) |
| `src/divui.js`, `src/divui.css` | The page (plain JavaScript, no frameworks); the CSS is embedded into the JS at build time |
| `src/divui.asp` | Merlin add-on page shell |
| `src/catalog.txt`, `src/services.txt`, `src/oui.txt` | Block-list catalog, service domains, device maker table |

## Publishing a new version

1. Raise `VERSION=` at the top of `src/divui.sh`.
2. Build: `cd src && sh build.sh`, then copy `src/divui-install.sh` to the repository root.
3. Put the same version number in `version.txt`. Routers compare it with their own version when someone presses **Check for updates**.
4. Commit and push. GitHub can take a few minutes to serve the new files.

## Contributing

Issues and pull requests are welcome. Especially useful:
- Reports from other router models and firmware versions
- Missing domains for a service (TikTok, games, …)
- Translations and accessibility fixes

Please keep router-side code compatible with old busybox: no `awk` functions, no `seq`, and no `$(( ))` on values that can be empty.

## Credits

- [Diversion](https://diversion.ch) by thelonelycoder: the ad blocker DivUI controls
- [Asuswrt-Merlin](https://www.asuswrt-merlin.net) by RMerlin: the firmware and its add-on API
- amtm and Entware

## License

MIT. See [LICENSE](LICENSE).
