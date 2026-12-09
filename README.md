# headless-anywhere

Take a headless Linux machine (no monitor, no keyboard) on the road. Get it onto hotel, café and airport Wi-Fi, including networks with a captive-portal login page. It is designed so that a failed or unconfirmed switch ends with the machine back on a network you control: your phone's hotspot. That rests on the setup being right, which the [Quick start](#quick-start) checks step by step.

**What you need.**
- *The machine:* Linux with systemd, Wi-Fi managed by NetworkManager, a hotspot profile that connects at boot without anyone logged in, and, during setup, a way to recover by hand (a monitor and keyboard, or Ethernet).
- *The laptop (optional helper):* an SSH destination for the machine that stays the same on every network (an overlay VPN such as Tailscale), and key-based SSH login.
- *Portals:* logging in to captive portals is best effort. It works on common forms, not on every portal.

> **Status: draft.** The workflow and the original scripts were built and used on one machine (a GMKtec EVO-X3 running Ubuntu 26.04.1) in December 2026. This repository is a generalized version of those scripts. The generalized code passes the automated tests in `tests/` (fake NetworkManager, fake systemd, fake portal). A first **supervised field test** on the EVO-X3 (December 8, 2026) passed the install, the portal dry runs and three real joins; most failure cases have not been tried on hardware yet, and the changes made after that test are tested with the fakes only ([Field test of this repository](#field-test-of-this-repository-evo-x3-dec-8-2026)). Until it has passed the [Quick start](#quick-start) on your machine (a reboot, a failed join, and an SSH test on a real target network), keep a recovery path available: a monitor and keyboard, or Ethernet. See [Tested versus untested](#tested-versus-untested). License: [MIT](LICENSE).

---

## Contents

- [The problem](#the-problem)
- [How this started](#how-this-started)
- [What it does](#what-it-does)
- [Quick start](#quick-start)
- [Architecture](#architecture)
- [Supported platforms and prerequisites](#supported-platforms-and-prerequisites)
- [Installation](#installation)
- [Configuration](#configuration)
- [Usage](#usage)
- [Captive portal authentication](#captive-portal-authentication)
- [Connection recovery and fallback behavior](#connection-recovery-and-fallback-behavior)
- [Security considerations](#security-considerations)
- [Known limitations](#known-limitations)
- [Troubleshooting](#troubleshooting)
- [Tested versus untested](#tested-versus-untested)
- [Uninstalling](#uninstalling)
- [Repository layout](#repository-layout)

---

## The problem

A headless computer that only has Wi-Fi is easy to manage at home: it joins your home network and you SSH in. Travel breaks this.

- **Each place has a different network.** To join one you have to tell the machine its name and password. On a machine without a screen, that means telling it over the network it is currently on.
- **Switching networks cuts you off.** The machine usually has one Wi-Fi radio, so when it leaves network A for network B, your SSH session over A drops. If B doesn't work, you can't reach the machine to undo the change.
- **Captive portals are a chicken-and-egg problem.** Hotel networks often let a device associate but block everything until someone fills in a web form (room number, surname, e-mail, "I accept"). On the hotel network observed while building this, devices couldn't even reach each other over TCP before that login (ping worked, SSH didn't). So you can't reach the machine to log it in, and it can't log itself in because there is no one at a browser.
- **A wrong autoconnect setting is a lockout.** If the machine reboots and prefers a network that isn't there, or one that needs a portal login, it may never come back. With no keyboard and monitor, the only fix is physical.

headless-anywhere solves this with one rule: there is always a network the machine can return to on its own. Everything else is built to make leaving that network safe.

## How this started

*This section is the author's account. DESIGN_NOTES.md separates documented history from recollection.*

While travelling across the United States, the author found a Cyber Monday deal at Micro Center on a **GMKtec EVO-X3** mini PC with **128 GB of RAM** (an AMD Ryzen AI MAX+ 395 with a large unified memory, attractive for running big language models locally). Getting it meant an Uber ride of about an hour each way. The author was travelling without a monitor or keyboard, so a friend lent them for the initial setup. After that, the machine was to run completely **headless**: a powerful local AI workstation carried from city to city and hotel to hotel.

That raised the networking problem above. The solution started from one observation: **the phone's Wi-Fi hotspot is the one network that is always present.** It travels with you, has the same name and password everywhere, and is under your control. Configured as the machine's default network, it gave a predictable way in: from the laptop, over SSH, to a machine on that hotspot. (In the documented sessions, SSH went over [Tailscale](https://tailscale.com/), which keeps the same address on any network.)

The hotspot is a poor network for real work, though: it uses mobile data, and the box was downloading language models of up to about 110 GB. So the scripts in this repository were written to move the machine onto the hotel's Wi-Fi, get through the hotel's login page with a headless browser, and fall back to the hotspot by itself whenever anything goes wrong. They were written over a few days in December 2026, through hotel networks with and without login pages, in sessions with an AI coding assistant. [DESIGN_NOTES.md](DESIGN_NOTES.md) tells that story in detail.

## What it does

- **`wifi-join`** (runs on the headless machine, as root):
  - Before leaving the fallback network (your hotspot), checks that the machine could get back to it unattended: one Wi-Fi profile with that name, on a Wi-Fi interface NetworkManager manages, available at boot without a login, with its password stored system-wide. If anything is wrong, it changes nothing and says what to fix.
  - Makes the fallback the **only** Wi-Fi profile that connects automatically, with top priority and unlimited retries, and refuses to leave if any of those settings can't be written.
  - Starts an independent **guard timer**, and refuses to leave if it can't. The guard sends the machine back to the fallback if it is offline on another network, if a provisional or test run is past its deadline, or if the join worker died before the run was settled, even if `wifi-join` itself crashed or hung.
  - Creates a manual-only NetworkManager profile for the target network, then **detaches** into a transient systemd unit so it keeps going when your SSH session drops.
  - Joins the network, checks whether the internet is really reachable, and if not, runs **`portal_login.py`**. That script drives a headless Chromium-based browser through the captive portal: it fills in e-mail, name, room, access code and similar fields, ticks the terms box, unticks marketing opt-ins, declines marketing, and clicks the most likely "Connect" button. It saves a screenshot and the HTML of every step.
  - Optionally keeps the new network only if you reach the machine over SSH on it and confirm (**provisional join**, `--confirm-within MIN`). Internet access alone doesn't prove that you can still manage the machine.
  - Watches the connection afterwards. If the internet stops working, it retries the portal once, then **goes back to the fallback**.
- **`wifi-remote`** (runs on your laptop): the same actions over SSH. `join` is provisional by default: it starts the join, waits for the machine over authenticated SSH, confirms the join from the new network, and reports what happened to that run: joined, back on the hotspot, or not verifiable.

Why this approach is useful:

- **Nothing runs at boot.** After a reboot, NetworkManager connects the hotspot simply because it is the only network allowed to autoconnect. No custom boot-time service can break the one path you need.
- **Every failure ends on the same known network.** Any failure, and also `systemctl stop wifi-join`, ends with the machine back on the hotspot, or waiting for it.
- **The machine logs itself in.** Through a captive portal nobody can reach the machine, so a headless browser on the machine does the login.
- **Everything is logged with screenshots.** When a portal defeats the heuristics, you can see exactly what the browser saw and adjust.

## Quick start

This is the whole path from a Linux machine to a tested setup, in order. Each step ends with a check. Do all of it **with a recovery path**: a monitor and keyboard, or an Ethernet cable to a network you can reach the machine on. The commands are for Ubuntu and Debian; the original machine ran Ubuntu 26.04.1.

1. **NetworkManager manages the Wi-Fi.**
   ```sh
   nmcli -f DEVICE,TYPE,STATE dev
   ```
   *Check:* one line has type `wifi` and a state other than `unmanaged`. Ubuntu Desktop does this out of the box. Ubuntu Server's netplan normally uses systemd-networkd, and then the Wi-Fi device is `unmanaged` or missing. Install `network-manager`, set `renderer: NetworkManager` in your netplan file, and apply it from the console with `sudo netplan try`, which reverts the change after 120 seconds unless you confirm it. If you let it time out or cancel it, check that the old configuration really came back (`networkctl`, `nmcli dev`) before going on. That switch of renderer was not tested with this project.

2. **The hotspot profile.** Turn the phone's hotspot on and keep its name and password fixed. Create a system-wide profile for it. With `nmcli` run through `sudo`, the profile and its password are stored for the whole system, so it works at boot without anyone logged in:
   ```sh
   sudo nmcli con add type wifi con-name "My Phone Hotspot" ssid "PhoneSSID" \
        wifi-sec.key-mgmt wpa-psk wifi-sec.psk 'hotspot-password'
   nmcli -g connection.permissions,802-11-wireless-security.psk-flags con show "My Phone Hotspot"
   ```
   *Check:* the second command prints an empty line and `0`. (Whether the password is really saved is checked later, by `sudo wifi-join --check`.) Note the **profile name** (`My Phone Hotspot`); it is what headless-anywhere calls the fallback. The phone has to be on and nearby whenever the machine reboots or falls back. Some phones turn the hotspot off when no device has used it for a while; if yours does, look for a setting that keeps it on.

   Then, from the console, connect to it and find the machine's address on the hotspot:
   ```sh
   sudo nmcli con up "My Phone Hotspot"
   nmcli -g IP4.ADDRESS dev show wlan0        # your Wi-Fi interface, from step 1
   ```
   *Check:* `nmcli con up` reports success and the second command prints an address such as `10.x.y.z/24`. (Over Ethernet only, your session stays up; on a Wi-Fi-only machine, do this at the console.)

3. **An SSH server, and SSH from the laptop over the hotspot.** On the machine:
   ```sh
   sudo apt install openssh-server
   sudo systemctl enable --now ssh
   ```
   Put your laptop on the same hotspot, copy your key (`ssh-copy-id user@ADDRESS`, with the address from step 2), and connect.
   *Check:* `ssh user@ADDRESS` logs in without a password prompt. Polling from the laptop (`wifi-remote`) needs key login.

4. **A management address that survives switching.** Install Tailscale (or another overlay VPN), log in, and make sure it starts at boot. For an unattended machine, consider disabling key expiry for it in the Tailscale admin console.
   *Check:* from the laptop, on any network, `ssh user@machine-tailscale-name` works. This is the address you use from now on.

5. **Unattended boot.** If the disk is encrypted, it must unlock without a passphrase (the EVO-X3 used clevis with the TPM). If the machine should come back after a power cut, enable "restore on AC power loss" (or similar) in the firmware, if it has one.

6. **Install.** Copy this repository to the machine (it has no public URL yet):
   ```sh
   scp -r headless-anywhere user@machine:            # on the laptop
   ```
   Then, on the machine:
   ```sh
   sudo apt install network-manager curl python3-venv
   # Google Chrome (x86-64 only); elsewhere see "Supported platforms"
   wget https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
   sudo apt install ./google-chrome-stable_current_amd64.deb
   # a dedicated user for the portal browser (recommended, see Security)
   sudo useradd --create-home --shell /usr/sbin/nologin ha-portal
   cd headless-anywhere
   sudo ./install.sh --fallback "My Phone Hotspot" --user ha-portal
   ```
   (If the scripts are not executable after copying, use `sudo bash install.sh ...`.) **The installer changes autoconnect for every Wi-Fi profile on the machine:** the hotspot becomes the only one that connects by itself. It shows the list and asks first; **answer `y`**, because the reboot test in step 9 depends on it. It saves the previous settings so [uninstalling](#uninstalling) can tell you how to restore them.
   *Check:* the health check ends with `result: ready`, including a line `OK    browser starts as 'ha-portal'`, and the installer ends with `Installed, the checks pass, and the autoconnect policy is in place.` Then:
   ```sh
   sudo wifi-join --enforce --dry-run      # prints nothing: no autoconnect change left to make
   ```
   If the health check fails, the installer says `NOT READY` and exits with an error, and nothing was installed or changed. If you declined the policy, it says `NOT APPLIED`: run `sudo wifi-join --enforce` before the reboot test.

7. **Your portal details.** Edit the portal user's profile (e-mail, name; see [Configuration](#configuration)):
   ```sh
   sudo -u ha-portal nano /home/ha-portal/.config/headless-anywhere/portal.json
   ```

8. **The portal login, offline.** As a normal user (not root), run the login against a fake portal on `127.0.0.1`:
   ```sh
   tests/portal-dry-run.sh
   ```
   *Check:* `PASS: logged in, declined marketing, unticked the newsletter`.

9. **Reboot test.** First check that `sudo wifi-join --enforce --dry-run` prints nothing (the policy from step 6 is in place). With the hotspot on, `sudo reboot`. Wait, then SSH in over the management address.
   *Check:* `wifi-join --on-fallback && echo on the fallback` prints `on the fallback`.

10. **A test join, and SSH on the target network.** Pick a network you can reach that is not your hotspot: an open network, or a WPA/WPA2 network whose password you know (add `--psk -` to type it). If the machine is also on Ethernet, unplug it for this step: an SSH session over Ethernet proves nothing about the Wi-Fi path. **Before unplugging, make sure a monitor and keyboard are connected and working**: with Ethernet gone, the console is your only way back if Wi-Fi recovery fails.
    ```sh
    sudo wifi-join "Some Network" --test 5 --confirm-within 3     # add --psk - for a WPA network
    ```
    It prints a line such as `RUN 20261208-101500-Some_Network`. Your session drops. SSH in again over the management address, then:
    ```sh
    run=20261208-101500-Some_Network            # the name it printed
    wifi-join --result "$run"                   # expect: online
    sudo wifi-join --confirm "$run"             # proves SSH works on that network
    ```
    *Check:* `--confirm` prints `confirmed: ...`. Five minutes after it got online, `wifi-join --result "$run"` says `ended: ... test mode ended; back on the fallback`, and you can still SSH in.

    Then a join that must fail. `--psk` replaces the saved password of a profile, so use a network whose profile you don't need, and delete it afterwards:
    ```sh
    sudo wifi-join "Other Network" --psk - --test 5    # type a wrong password
    # SSH in again after a few minutes
    run=20261208-102000-Other_Network                  # the new name it printed
    wifi-join --result "$run"
    sudo nmcli con delete id "Other Network"
    ```
    *Check:* the result says the join failed and the machine is back on the fallback.

11. **The laptop helper.** On the laptop, create `~/.config/headless-anywhere/remote.conf` (see [`examples/remote.conf.example`](examples/remote.conf.example)) and run:
    ```sh
    bin/wifi-remote check
    bin/wifi-remote join "Some Network" --test 5
    ```
    *Check:* it ends with `joined and confirmed over SSH` and exit status 0.

Before relying on it while travelling, also exercise the cases in [Field tests still to run](#field-tests-still-to-run), and keep the recovery path until they pass.

## Architecture

### Two networks, two roles

| | Fallback network | Target network |
|---|---|---|
| Typical example | Your phone's Wi-Fi hotspot | Hotel, café, airport, office Wi-Fi |
| Role | **Control:** always reachable, predictable | **Data:** faster or unmetered, but unpredictable |
| Autoconnect | Yes, priority 100, unlimited retries | Never (`autoconnect no`, priority -100) |
| Who connects it | NetworkManager, automatically | `wifi-join`, on request |
| Captive portal | No | Often |
| Trust | You control it | Hostile by assumption |

The machine has one Wi-Fi radio, so it is on exactly one of these at a time. An overlay VPN such as Tailscale keeps the machine at the same address on both, so the same `ssh` command works before and after a switch.

```mermaid
flowchart LR
    laptop["Your laptop"]
    ts(("Tailscale or another overlay VPN"))
    box["Headless machine with one Wi-Fi radio"]
    phone["Phone hotspot: fallback, always autoconnects"]
    hotel["Hotel or cafe Wi-Fi: target, manual only, may have a captive portal"]
    laptop -->|ssh, same address on any network| ts
    ts --> box
    box ---|Wi-Fi, one network at a time| phone
    box ---|Wi-Fi, one network at a time| hotel
```

### Components

| Component | Where | What it is |
|---|---|---|
| `bin/wifi-join` | machine: `/usr/local/sbin/wifi-join` | Bash. Preflight, policy, profile handling, join, watch, fallback, guard, status and health check |
| `lib/portal_login.py` | machine: `/usr/local/lib/headless-anywhere/` | Python + Playwright. Headless captive-portal login |
| venv | machine: `/usr/local/lib/headless-anywhere/venv` | Python virtual environment with Playwright |
| `wifi-join.service` | machine, transient | One join and its watch loop. Created by `systemd-run`, gone after it ends or the machine reboots |
| `wifi-join-guard.timer` | machine, transient | Runs `wifi-join --guard` 6 minutes after the first join, then every 2 minutes, until reboot |
| `/etc/headless-anywhere/config` | machine, root | Settings (fallback profile, portal user, browser...) |
| `/var/log/headless-anywhere/<run>/join.log` | machine, root only | The log of each join |
| `/run/headless-anywhere/` | machine, root | Lock, per-run request files (portal details, deleted when read), each run's one-line state, confirmations |
| `~ha-portal/.config/headless-anywhere/portal.json` | machine, portal user | Your details for portal forms |
| `~ha-portal/.local/state/headless-anywhere/runs/<run>/` | machine, portal user | `portal.log`, `stepNN.png/.html`, written by the browser process itself |
| `bin/wifi-remote` | laptop | Bash. Runs the above over SSH and reports each run's outcome |

### The workflow

```mermaid
flowchart TD
    start["sudo wifi-join SSID with options"] --> lock{"Options valid? No other wifi-join command running?"}
    lock -->|no| refuse["Refuse with a message. Nothing has changed."]
    lock -->|yes| pre{"Preflight: one fallback Wi-Fi profile, managed interface, usable at boot, password stored system-wide? SSID not the fallback? Target profile matches the SSID?"}
    pre -->|no| refuse
    pre -->|yes| policy{"Policy written without errors? Fallback autoconnects with priority 100 and unlimited retries, every other Wi-Fi profile does not"}
    policy -->|no| refuse
    policy -->|yes| profile["Create or update the target profile: manual only, priority -100, fixed MAC, password if given"]
    profile --> guardstart{"Guard timer running, with the same config?"}
    guardstart -->|no| refuse
    guardstart -->|yes| detach["Print RUN name, start the detached unit wifi-join.service and return. SSH over Wi-Fi drops now."]
    detach --> up{"nmcli con up, 30 s limit each, 3 attempts"}
    up -->|fails| back["Back to the fallback"]
    up -->|ok| check{"Check URL answers 204 over the Wi-Fi interface?"}
    check -->|yes, no portal| online["ONLINE"]
    check -->|no| portal["portal_login.py as the portal user: up to 8 pages, 240 s limit"]
    portal -->|online| online
    portal -->|fails or stops| back
    online --> prov{"Provisional?"}
    prov -->|yes| confirm{"sudo wifi-join --confirm RUN over SSH in time?"}
    confirm -->|no| back
    confirm -->|yes| testq
    prov -->|no| testq{"Test mode?"}
    testq -->|yes| waitmin["Stay the given minutes"] --> back
    testq -->|no| watch["Watch: check every 30 s"]
    watch -->|3rd failed check| retry["Run the portal login once more"] --> watch
    watch -->|5th failed check| back
    watch -->|NetworkManager moved to another network| stop["Exit, and go back to the fallback unless already on it"]
    back --> nm["Fallback up, 4 attempts. If the hotspot is gone, the target is taken down so NetworkManager connects the fallback when it reappears"]
```

The guard runs on its own timer (6 minutes after the first join, then every 2 minutes, until reboot), independently of `wifi-join`. It reads the deadlines each run records, so a hung or dead worker can't keep the machine on a network nobody confirmed:

- **Setup:** a run must report `online` within 10 minutes of its worker starting. That deadline is recorded before the worker can switch networks. Past it (plus 1 minute of grace), or if the worker died while joining, the guard returns the machine even if the target network has internet.
- **Confirmation and test time:** recorded when the run gets online, enforced the same way.
- **A return that can't finish:** a return is complete only when the Wi-Fi is on the fallback, or free so that NetworkManager connects the fallback when it appears (it never autoconnects a busy device). While another profile still holds the interface (the hotspot was away and taking the target down failed), the run stays `returning: ...` and the guard tries again at every check, each attempt bounded to 200 seconds. If NetworkManager can't even say which profile holds the interface, the return also stays pending: only seeing the fallback, or a disconnected interface, ends it. A pending return stays the guard's job until a new join's worker has actually started and taken it over (from then on, that worker's exit returns to the hotspot).

Each run's public status goes through these phases: `joining`, `online`, `returning: ...` (only if a return can't finish), `ended: ...`.

```mermaid
flowchart TD
    g0["wifi-join --guard"] --> r0{"A run still returning, and no join worker running?"}
    r0 -->|yes| g4
    r0 -->|no| d0{"Joining past its setup deadline; online past its confirmation or test deadline; or its worker dead before the run settled?"}
    d0 -->|yes| g4
    d0 -->|no| g1{"On the fallback, or online?"}
    g1 -->|yes| g2["Reset the counter and re-apply the autoconnect policy"]
    g1 -->|no| g3{"Offline count reached? 4 if wifi-join runs, 2 if not"}
    g3 -->|yes| g4["Stop wifi-join and bring up the fallback; free the radio on every failed try"]
    g3 -->|no| g5["Count and wait for the next check"]
    g4 --> g6{"Wi-Fi on the fallback, or free?"}
    g6 -->|yes| g7["Run ended"]
    g6 -->|no| g8["Run stays returning: retry at the next check"]
```

### Why it is built this way

- **Transient units, not enabled services.** `systemd-run` gives the join a life of its own: it survives the SSH drop, can be stopped with `systemctl stop wifi-join`, and disappears at reboot. Not enabling anything at boot is deliberate. The reboot path is NetworkManager plus one autoconnect profile, the simplest thing that can work.
- **Check the way back before leaving.** The same preflight runs in `--check`, in the installer and before every join. A hotspot profile that only works after a desktop login would pass a casual look and fail at the first unattended reboot.
- **The policy is enforced, not just documented.** In the original project, keeping the hotspot as the default was at first a rule the author stated and the assistant followed. After the author stressed that a changed default meant a lockout, it became code: every run, and every guard check, restores it.
- **Two independent watchdogs.** `wifi-join` handles its own failures. The guard is a separate process on a separate timer that only looks at two facts: which network is up, and whether the internet works. It catches the cases where `wifi-join` itself is the problem. A join doesn't start without it.
- **Internet access is not management access.** A guest network can let web traffic through and still block SSH or the VPN. Only a confirmation that arrives over SSH proves the machine is still manageable, so remote joins are provisional by default.
- **A real browser, not `curl`.** Portals are JavaScript applications served by many different vendors. A headless Chromium handles redirects, scripts and pop-ups. Heuristics instead of per-portal scripts let one tool cover unknown portals, and the per-step screenshots show what went wrong when they don't.
- **The browser runs unprivileged and sandboxed.** `wifi-join` needs root to change networks. The browser, a large attack surface pointed at a hostile network, runs as a separate user with Chromium's sandbox on, and writes its own files. Root never writes into that user's home.
- **Fixed MAC on joined networks.** Portals usually remember the MAC address they let in. With the card's real (`permanent`) MAC, a later re-join of the same hotel network may skip the form. In the original project, a re-join the next day went straight online. That the portal remembered the MAC is the likely explanation, but it was not verified. This trades privacy for convenience; see [Security considerations](#security-considerations).

## Supported platforms and prerequisites

headless-anywhere needs very little: **Linux with systemd, NetworkManager managing the Wi-Fi interface, bash, Python 3.9+, curl, and a Chromium-based browser that Playwright can drive.** The hardware doesn't matter, as long as Linux has a working Wi-Fi driver.

| Platform | Status |
|---|---|
| GMKtec EVO-X3 (AMD Ryzen AI MAX+ 395, MediaTek MT7925 Wi-Fi), Ubuntu 26.04.1 LTS, kernel 7.0, systemd 259, Python 3.14, Google Chrome 158 | **Original scripts used here, Dec 2026.** This generalized version: not yet run there |
| Other x86-64 machines with Ubuntu Desktop, Debian, Fedora, Arch... where NetworkManager manages Wi-Fi and Google Chrome is installed (mini PCs, NUCs, a laptop used with the lid closed) | Expected to work, **untested** |
| ARM64 single-board computers such as a Raspberry Pi 4/5 on Raspberry Pi OS (Bookworm and later use NetworkManager) | Plausible with `BROWSER=/usr/bin/chromium` or `BROWSER=bundled` (Google Chrome's Linux packages are x86-64), **untested** |
| Ubuntu Server with the default netplan → systemd-networkd renderer; plain wpa_supplicant; iwd alone; ConnMan | **Not supported** unless you switch Wi-Fi to NetworkManager ([Quick start](#quick-start), step 1) |
| Non-systemd distributions (OpenRC, runit...) | **Not supported** (`systemd-run` is central) |
| Laptop side (`wifi-remote`): Linux with bash and OpenSSH | The original (`evo-wifi`) was used. This rewrite: tested with a fake ssh only |
| Laptop side on macOS | Written to work with macOS's bash 3.2, **untested** |

On the machine, the installer checks for: `systemctl`, `systemd-run`, `nmcli` (with NetworkManager running and managing a Wi-Fi device), `curl`, `runuser` and `flock` (util-linux), `timeout` (coreutils), `python3` ≥ 3.9 with `venv`, and the chosen browser. It installs **Playwright for Python** (from PyPI) into its own venv. That needs internet once, at install time. Nothing is installed system-wide by the installer. On Debian/Ubuntu, the usual missing pieces are `python3-venv` and the browser. With `--browser bundled`, Playwright's Chromium may also need system libraries; `wifi-join --check` starts the browser and shows the error if it can't.

**Strongly recommended:** an overlay VPN that gives the machine a stable address on any network. The original setup used Tailscale. Without one, you can still reach the machine on the hotspot's LAN when your laptop is on the hotspot too. But after a switch you can only reach it on the new network's LAN, if that network even allows it, and `wifi-remote` can't follow it.

## Installation

The [Quick start](#quick-start) shows the whole sequence. The installer itself, on the machine:

```sh
sudo ./install.sh --fallback "My Phone Hotspot" --user ha-portal
```

The settings in effect are the existing `/etc/headless-anywhere/config` (on a first install, the example) with the options you give applied to it; the installer prints them first, and every check, the health check and the autoconnect policy use them. So `sudo ./install.sh --user ha-portal` on an installed machine switches to the dedicated user and keeps everything else. `--fallback` is required only on the first install.

- `--fallback` is the **NetworkManager profile name** of your hotspot (`nmcli -f NAME,TYPE con show`), not necessarily its SSID.
- `--user NAME` sets who runs the portal browser. The default is the user who ran `sudo`, but a dedicated user with no SSH keys or admin rights is safer; the installer says so if the user has either. It must not be root.
- `--iface wlan0` is needed only if NetworkManager manages more than one Wi-Fi interface.
- `--browser chrome|bundled|/path/to/browser` (default `chrome`). `bundled` makes Playwright download its own Chromium. A path such as `/usr/bin/chromium` uses an existing browser. Both are untested.

The installer:

1. Refuses to run while a join is active or a return to the hotspot is pending. Checks the prerequisites above, the Wi-Fi interface, that the fallback profile exists, and the browser. It stops with a specific message on the first problem.
2. **Stages** the new version in `/usr/local/lib/headless-anywhere/.stage`, next to the installed one, without replacing anything: the portal script, `wifi-join`, and a fresh venv with Playwright in its own folder (`venvs/`). It creates `portal.json` for the portal user if it doesn't exist (mode 0600, owned by that user, at `PORTAL_PROFILE` if the config sets it).
3. Runs the **staged** `wifi-join --check` with the settings in effect: the same fallback preflight as a join, and one browser start as the portal user. **If that fails, the installer stops with `NOT READY` and exit status 1: the installed version, its config and your networks are as they were.**
4. Shows the autoconnect changes and **asks whether to apply them**: the fallback autoconnects with priority 100 and unlimited retries, and every other Wi-Fi profile stops autoconnecting, now and on every later join and guard check. The list comes from the staged `wifi-join --enforce --dry-run`, the same code that applies the policy. Changing these settings doesn't disconnect anything.
5. Takes the lock that the guard and `wifi-join` commands use, and checks again that no join is running and no return to the hotspot is pending (one may have started while you read the prompt). If one is, it stops there: nothing is installed, and the guard timer keeps running to finish the return. Otherwise it stops the guard timer if one is running (it is only needed during a join, and the next join starts it again), so no guard check can apply a half-installed config.
6. Replaces `/usr/local/sbin/wifi-join`, the portal script, the venv (a link switched to the new folder) and `/etc/headless-anywhere/config` (showing what changed), each by an atomic rename whose result is checked, then compares the installed files with the ones that were checked. If any step fails, it stops and says the update is `INCOMPLETE` (run it again); your networks were not changed. **A new fallback takes effect only together with its policy:** if you change `--fallback` and decline the policy, the installed config, with the old fallback, is kept.
7. If you agreed, saves the profiles it is about to change in `/etc/headless-anywhere/autoconnect-before` (first time only), applies the policy, and checks it: `wifi-join --enforce --dry-run` must succeed and list nothing left to change. **The final line says which case you are in:** `the autoconnect policy is in place`; `NOT APPLIED` (you declined: until you run `sudo wifi-join --enforce`, a reboot may not come back on the hotspot); or `could NOT be applied or verified` (exit status 1, also when the check itself failed, for example because NetworkManager did not answer).

A fresh venv is built on every run, so updating needs internet and takes a minute (pip's cache helps).

It doesn't switch networks, enable services, or touch SSH, the firewall or Tailscale. Running it again is safe, and it is how you update: copy the new version over and run it again.

On the **laptop**, nothing needs installing: run `bin/wifi-remote` from the repository (or copy it into your `PATH`) and create its config file (below).

## Configuration

### `/etc/headless-anywhere/config` (machine)

A shell file read by `wifi-join` as root. It must be owned by root and not writable by others; `wifi-join` refuses to run otherwise. See [`examples/config.example`](examples/config.example).

| Setting | Default | Meaning |
|---|---|---|
| `FALLBACK` | (required) | NetworkManager profile name of the fallback network |
| `PORTAL_USER` | (required) | Unprivileged user that runs the browser |
| `WIFI_IFACE` | auto | Wi-Fi interface, if NetworkManager manages more than one |
| `BROWSER` | `chrome` | `chrome`, `bundled`, or an absolute path to a Chromium-based browser |
| `BROWSER_SANDBOX` | `yes` | Chromium's sandbox. `no` only if `--check` shows the browser can't start with it |
| `CHECK_URL` | `http://connectivitycheck.gstatic.com/generate_204` | Must answer HTTP **204** only when the internet really works. Fetched over the Wi-Fi interface, redirects not followed |
| `CLONED_MAC` | `permanent` | MAC used on joined networks: `permanent` (tested) or `stable` (per-network address; untested here) |
| `LOG_DIR` | `/var/log/headless-anywhere` | Root-only run logs |
| `RUNS_DIR` | `~PORTAL_USER/.local/state/headless-anywhere/runs` | Screenshots and HTML, written by the portal user |
| `PORTAL_PROFILE` | `~PORTAL_USER/.config/headless-anywhere/portal.json` | Your details for portal forms |

### `portal.json` (machine, portal user)

Your details for portal forms, all optional: `email`, `name`, `first_name`, `last_name`, `phone`, `zip`. Per-stay values such as the room number or a voucher code are better passed on the command line. Command-line values override the file. Keep it mode 0600. **Don't put real passwords here** (see [Security considerations](#security-considerations)).

### `~/.config/headless-anywhere/remote.conf` (laptop)

```sh
# any ssh destination; ideally a ~/.ssh/config alias for the Tailscale name
HOST=my-headless-box
# minutes to wait for the result of a join or fallback
WAIT_MIN=20
# minutes the machine waits for wifi-remote to confirm a join over SSH
CONFIRM_MIN=10
```

Only `KEY=value` lines are read; the file isn't executed. Quotes and trailing `# comments` are removed. `WAIT_MIN` (0–240; 0 checks once) and `CONFIRM_MIN` (1–120) are whole minutes, read as decimal. `HA_REMOTE_HOST=...` overrides `HOST`.

### Optional: sudo without a password for `wifi-join`

By default `sudo` asks for your password, and `wifi-remote` runs `ssh -t` so you can type it. To skip that, see [`examples/sudoers.example`](examples/sudoers.example). It allows exactly `/usr/local/sbin/wifi-join` and should be installed with `visudo`. Anyone who gets your account can then switch the machine's Wi-Fi, create Wi-Fi profiles and keep a provisional join. The rule relies on sudo's default `env_reset`; don't add `SETENV` to it. Logs, configuration and run state live in root-owned directories, so the rule gives no way to write them.

## Usage

### The fallback network

The hotspot needs a system-wide NetworkManager profile on the machine ([Quick start](#quick-start), step 2). `wifi-join --check` verifies it. Tips for the hotspot itself:

- Keep its **name and password fixed**. A phone that changes them breaks the fallback.
- If the machine's Wi-Fi is old, a **2.4 GHz** hotspot is the most compatible. The EVO-X3 used a 2.4 GHz, 20 MHz hotspot. That band was the phone's setting, not a requirement of this tool.
- iPhones only advertise the Personal Hotspot under some conditions. How well an iPhone works as an always-on fallback is **untested**.
- On the hotspot the machine uses mobile data. The original setup's model-download script paused whenever the active connection was the hotspot. Marking the profile as metered (`sudo nmcli con modify "My Phone Hotspot" connection.metered yes`) is another way to signal it to software that checks; that wasn't tested.

### SSH access

- **Over Tailscale (recommended):** `ssh user@machine-name` (MagicDNS) or its `100.x.y.z` address. It works on the hotspot and, after a successful switch, on the hotel network, if that network lets the VPN through.
- **Over the hotspot's LAN:** connect your laptop to the same hotspot, then use the machine's address from the phone's list of connected devices, or `machine-name.local` if the machine runs `avahi-daemon`. This address changes from session to session.
- During a switch your session drops. That is expected: the radio leaves the network you are connected through.

### Switching to another network

Always do the first attempt on a new network in **test mode**. It stays for the given number of minutes and then returns to the hotspot whatever happens:

```sh
sudo wifi-join "Hotel_Guest" --room 1234 --last-name Doe --test 5
```

Then for real. Add `--confirm-within MIN` to make it provisional (recommended when you are not next to the machine; `wifi-remote join` does this for you):

```sh
# open network with a captive portal that asks for room and surname
sudo wifi-join "Hotel_Guest" --room 1234 --last-name Doe --confirm-within 10

# WPA password, no portal (the password is asked without echo; -t matters over ssh)
sudo wifi-join "Cafe WiFi" --psk -

# voucher / access-code portal
sudo wifi-join "Airport-Free" --code 8F3K2

# portal that asks for e-mail and name (or put them in portal.json once)
sudo wifi-join "Conference" --name "Ann Example" --email ann@example.com
```

Each run prints its name (`RUN 20261206-170258-Hotel_Guest`) and that it started in the background. Your SSH session over Wi-Fi then drops. Reconnect (over Tailscale) and check:

```sh
wifi-join --result 20261206-170258-Hotel_Guest   # one line: joining, online, returning: ..., or ended: ...
sudo wifi-join --confirm 20261206-170258-Hotel_Guest   # keep a provisional join
sudo wifi-join --status                          # network, profiles, guard, last run and its log
```

```
* wifi-join.service - [systemd-run] /usr/local/sbin/wifi-join Hotel_Guest
     Active: active (running) since ...
interface wlan0: Hotel_Guest
My Phone Hotspot:802-11-wireless:yes:100
Hotel_Guest:802-11-wireless:no:-100
guard timer: active
run 20261206-170258-Hotel_Guest: online
  screenshots: /home/ha-portal/.local/state/headless-anywhere/runs/20261206-170258-Hotel_Guest
... joining 'Hotel_Guest' (run 20261206-170258-Hotel_Guest)
... captive portal: running headless login
... ONLINE on 'Hotel_Guest'; tailscale: 100.x.y.z
```

`--status` without `sudo` shows everything but the log. To go back to the hotspot at any time:

```sh
sudo wifi-join --fallback       # alias: --phone
```

If you typed a wrong Wi-Fi password, run the same `wifi-join` again with the right `--psk`: an existing profile's saved password is replaced. Only one `wifi-join` command that changes networks runs at a time; a second one is refused until the first has handed over to its background unit.

### From the laptop

```sh
bin/wifi-remote join "Hotel_Guest" --room 1234 --test 5
bin/wifi-remote join "Cafe WiFi" --psk -
bin/wifi-remote join "Office" --no-confirm     # not provisional
bin/wifi-remote fallback
bin/wifi-remote status
bin/wifi-remote check
```

`join` runs `sudo wifi-join ... --confirm-within CONFIRM_MIN` over SSH and reads the run name it prints. If `wifi-join` refuses (a mistyped option, an unusable fallback...), it stops at once with that message. Otherwise it accepts the session dropping and polls `wifi-join --result RUN` with key-based, non-interactive SSH through your normal SSH configuration (aliases and `ProxyJump` included), for up to `WAIT_MIN` minutes of elapsed time. When the run is online it confirms it with `sudo wifi-join --confirm RUN`, which works only if SSH reaches the machine on the new network. Exit status: **0** joined and confirmed, **1** the join failed or ended (it says whether the machine is back on the hotspot), **3** the result could not be verified in time. `fallback` passes on `wifi-join --fallback`'s exit status (5: on the hotspot, but the autoconnect policy could not be restored), or, if the session dropped, checks over SSH that the machine is on its fallback.

To change settings, edit `/etc/headless-anywhere/config` on the machine. To update the scripts, copy the repository over and run `install.sh` again.

### Health check

```sh
sudo wifi-join --check   # read-only; exit status 1 if anything is an ERROR
```

It runs the fallback preflight (NetworkManager, the interface and whether NetworkManager manages it, one fallback Wi-Fi profile, usable at boot, password stored system-wide, autoconnect settings), then checks that the fallback is in range now, other autoconnecting profiles, required commands, the venv and portal script, **starts the browser** as the portal user with the configured sandbox setting, and looks for the portal profile, Tailscale and the SSH server. Without `sudo` it does the same, but starts the browser only if you are the portal user.

## Captive portal authentication

### How the login works

When the check URL doesn't answer 204 after joining, `wifi-join` runs `portal_login.py` as the portal user, with a 240-second limit:

1. A fresh, throwaway browser profile opens `http://neverssl.com/`, a plain-HTTP site that portals can intercept and redirect. Chrome's automatic HTTPS upgrade is disabled for the same reason, and certificate errors are ignored because portals often serve mismatched certificates. The user agent is that of a normal desktop Chrome of the same version, not "HeadlessChrome". Chromium's sandbox is on unless `BROWSER_SANDBOX=no`.
2. For up to 8 pages:
   - It saves a screenshot and the HTML (`stepNN.png`, `stepNN.html`) and logs the URL and title.
   - If the check URL answers 204, it stops: online. This is the same check as `wifi-join`'s: `curl` over the Wi-Fi interface, redirects not followed.
   - It presses Escape to close stray pop-ups.
   - In every frame (portals often use iframes), it **fills visible fields** by matching their name, id, placeholder, label and nearby text (several languages):
     - e-mail
     - room (`room`, `habitación`, `quarto`, `Zimmer`, `chambre`)
     - last name and first name
     - access code, voucher, PIN or password (from `--code`)
     - postcode
     - phone
     - name
   - **Checkboxes:** terms-like boxes are ticked, including "custom" checkboxes whose real input is hidden behind a styled label. Boxes that look like marketing opt-ins (newsletter, marketing, promotions, offers, subscribe, news, updates, partners, third parties, advertising) are **never ticked, and unticked if the portal pre-ticked them**. Before each submission it checks that none of the boxes it recognizes is still ticked; if one can't be unticked, the login **stops** without submitting (exit status 3). Recognition is by these words, so it is a heuristic. **Radio buttons** labelled free, complimentary, basic or standard are chosen.
   - It **scores every button and link** in all frames and clicks the best one:
     - Words like connect, accept, agree, continue, log in, get online, free, proceed, join and OK count for it.
     - Cancel, decline, terms, privacy, premium, buy, pay, upgrade and social-login buttons are skipped.
     - Links that only open a pop-up (`data-toggle`/`data-bs-toggle`), and link texts ending in "?", are skipped.
   - **Yes/No answers are read in context.** If the surrounding text mentions marketing, newsletters or offers, **"No" is clicked**. **"Yes" to such a question is never clicked by default.** If "No" doesn't get through and only a marketing "Yes" is left, the login **stops** (exit status 3, `STOPPED: the portal seems to require agreeing to marketing` in the log) and `wifi-join` goes back to the hotspot. With `--allow-marketing`, it answers "Yes" only after "No" was clicked at least twice without getting online, and logs a `WARNING`.
   - The same button is not clicked more than twice on the same page. With nothing to click but fields filled, it presses Enter. With nothing to do twice in a row, it reopens the start page.
   - After a click it waits up to 15 s for the internet to come up.

So, by default, it submits: the field values you gave, "I accept"-style terms, and "No" to marketing. It never agrees to marketing unless you pass `--allow-marketing`, and the screenshots show every page it submitted.

Those rules come from real failures. On the first real portal, the original script kept clicking the question "Do you agree with the Marketing & Cookies Policies?". That question was a link that opened the policy pop-up, and the script clicked it on every one of its 8 steps. The script gave up and the machine went back to the hotspot. After the fix (skip pop-up triggers and questions, read Yes/No in context, limit repeats), the next attempt was online in about 30 seconds. (The original script then answered "Yes" by itself if "No" failed twice; this version asks for `--allow-marketing` first.)

### Testing the portal login without touching the network

`tests/portal-dry-run.sh` runs the real `portal_login.py`, with the installed venv and browser, against a fake portal on `127.0.0.1` (`tests/fake_portal.py`). The fake portal has a welcome page, a form with e-mail, name and room fields, a hidden terms checkbox, a pre-ticked newsletter box, a pop-up link and a marketing Yes/No question. The script doesn't change any network setting. Run it as a normal user:

```sh
tests/portal-dry-run.sh                                 # expects: logged in, marketing declined, newsletter unticked
tests/portal-dry-run.sh --reject-no                     # the portal refuses "No": expects a stop, nothing agreed
tests/portal-dry-run.sh --reject-no --allow-marketing   # expects "Yes" after two refused "No"s
tests/portal-dry-run.sh --sticky-opt-in                 # the newsletter box re-ticks itself: expects a stop, nothing submitted
```

### When a portal defeats it

1. `sudo wifi-join --status` shows the last run's log and its screenshot folder. Look at `stepNN.png` (copy them to your laptop with `scp`) and `portal.log`, which lists the fields it filled and every click.
2. Typical causes:
   - The portal wants a value you didn't pass (`--room`, `--last-name`, `--code`, `--email`).
   - The only working button scores below a decoy.
   - The portal insists on marketing consent (`STOPPED` in the log). Decide whether you accept that, then run again with `--allow-marketing`.
   - Login needs an SMS code or a social account. That can't be automated; see [Known limitations](#known-limitations).
3. Adjust the regular expressions in `lib/portal_login.py` (`GOOD_BTN`, `BAD_BTN`, `OPT_OUT`, `value_for`). Add a case to `tests/test_portal_heuristics.py`. Install the change with `sudo ./install.sh` again.
4. You can also run the login by hand as the portal user, while the machine is on the portal network (which means you are working through a session that will drop):
   `sudo -u ha-portal /usr/local/lib/headless-anywhere/venv/bin/python /usr/local/lib/headless-anywhere/portal_login.py --out /tmp/p --room 1234`

## Connection recovery and fallback behavior

The times below are **limits set in the code**, not measurements: this version has not yet been timed on real hardware. Measure them on your machine ([Field tests still to run](#field-tests-still-to-run)).

| What happens | What the machine does | Limits in the code |
|---|---|---|
| A mistyped option, another switch in progress, or the SSID is the fallback | Refuses before changing anything | |
| The fallback profile is missing, duplicated, not Wi-Fi, bound to another interface, restricted to a user, or its password is in a user keyring; or the Wi-Fi device is unmanaged or unavailable | Refuses before changing anything, and lists the problems | |
| An autoconnect setting can't be written, or the guard timer can't start | Refuses to leave the fallback | |
| The fallback changed between queuing the join and the worker starting (password removed, user restriction...) | The worker runs the same checks again before leaving, and refuses without switching | |
| Can't associate (wrong password, out of range) | 3 attempts, then back to the fallback | Each activation waits at most 30 s (`nmcli --wait`) |
| The worker stalls after switching, before it reports `online` (association, portal, anything) | Guard: back to the fallback, even if the target has internet | Setup deadline: 10 min after the worker starts, plus 1 min of grace, at the guard's next check |
| Portal login fails, or stops at a marketing question | Back to the fallback | 240 s for the login |
| Online, but `--confirm-within MIN` and nobody confirms over SSH | Back to the fallback. The guard enforces the same deadline if the worker hangs or dies, even when the network has internet | MIN minutes after getting online; the guard, from 1 minute later, at its next check |
| `--test MIN` | Back to the fallback; the guard enforces it too | MIN minutes after getting online |
| The join worker dies or is killed before the run is settled (pending confirmation or test) | Guard: records the result and goes back to the fallback | At the guard's next check |
| A confirmation arrives for an old run, from the hotspot, or after the deadline | Refused: only the current run, with a live worker, on its own network, before the deadline, can be confirmed | |
| Online, then the internet stops (portal session expired, checkout) | Retries the portal at the 3rd failed check, back to the fallback at the 5th | One check every 30 s |
| NetworkManager drops the network (access point gone) | `wifi-join` exits. NetworkManager or `wifi-join` brings the fallback up | |
| `wifi-join` crashed or was killed while the machine was offline | Guard: back to the fallback after 2 consecutive offline checks | First guard check 6 min after the first join, then every 2 min |
| `wifi-join` is running but stuck while offline | Guard: stops it and goes back after 4 consecutive offline checks | Same timer |
| Online, but SSH or the VPN is blocked on that network | **Only a provisional join catches this.** Without `--confirm-within`, the machine stays: it is online, so neither `wifi-join` nor the guard steps in | |
| `sudo systemctl stop wifi-join` or `sudo wifi-join --fallback` | Back to the fallback. `--fallback` finishes even if the switch cuts the SSH session running it, and exits 5 if it got there but couldn't restore the autoconnect policy | The unit has 4 min to stop (`TimeoutStopSec`) |
| Reboot or power-on | NetworkManager connects the fallback, the only autoconnect profile. Nothing from this tool starts | At boot. **The hotspot must be on** |
| The hotspot is off or out of range when the machine needs it | Tries 4 times, and after each failed try takes the other network down (NetworkManager never autoconnects a busy device), logs a warning. NetworkManager keeps retrying the hotspot (unlimited retries) and connects when it reappears | Each attempt waits at most 30 s, 10 s between attempts |
| ...and taking the other network down fails too, or NetworkManager can't say what holds the interface | The run stays `returning: ...`; the guard repeats the attempt at every check until the Wi-Fi is seen on the hotspot or disconnected. `sudo wifi-join --fallback` ends it, and so does a new join once its worker has started (if it fails to start, the return stays pending) | Each attempt 200 s at most |
| Shutdown while joined | Does not try to switch networks while the system is stopping | |

What it **can't** fix: the hotspot being off for good (the machine waits for it), the machine being off, or a broken SSH or Tailscale configuration. Some documented events from the original setup:

- After a planned reboot, the machine stayed offline for about five minutes, until the hotspot appeared.
- When the phone was carried out of range, the machine reconnected by itself about ten minutes later, when the phone was back.
- In a deliberate test that faked "offline" on a hotel network, the guard returned the machine to the hotspot.

## Security considerations

- **Public Wi-Fi is hostile.** Assume everyone on it can see and probe your machine. Before the first join:
  - Run a firewall that denies incoming connections. The original machine used ufw with "deny incoming" and fail2ban.
  - Allow SSH only where you need it. Allowing it only on the Tailscale interface is the tightest option.
  - Prefer key-only SSH (`PasswordAuthentication no`). The original machine allowed password login on purpose, so the author could get in from a device without the key. If you keep it, allow SSH only over the VPN, never on the public Wi-Fi. `wifi-remote` needs key login either way.
  - Bind other services (model servers, web UIs) to the Tailscale address only. The original setup did this for its image-generation web UI.
- **The portal form filler types your details into whatever page the network serves.** An attacker can run a Wi-Fi network with a hotel's name and a fake portal. Only put information you would type into any hotel portal into `portal.json` or the command line. **Never use `--code` for a real account password**: it fills any password field on any page.
- **It accepts terms on your behalf.** It ticks "I accept" boxes and clicks Accept or Connect. It recognizes marketing opt-ins and questions **by heuristics** (words such as newsletter, marketing, offers, partners near the box or question), so an opt-in worded differently can be missed. What it recognizes, it handles strictly: it never ticks those boxes, unticks pre-ticked ones and checks that they really are unticked before submitting (if one can't be unticked, it stops), and it answers "No" to recognized marketing questions; it agrees to marketing only with `--allow-marketing`. The screenshots in the run folder show what was submitted.
- **The browser runs as an unprivileged user, sandboxed.** Use a **dedicated portal user** with no SSH keys, no sudo rights and nothing else in its home: a compromised browser can read whatever that user can. Chromium's sandbox is on by default (`BROWSER_SANDBOX=yes`); `wifi-join --check` starts the browser with that setting so you see at once if your system doesn't allow it. Certificate errors are ignored inside the portal browser. It has a fresh, empty profile for each run, no saved logins or cookies, and is closed after the login. It isn't used for anything else.
- **Root and the portal user don't share files.** `wifi-join` (root) writes its logs to `/var/log/headless-anywhere` (root only) and its state to `/run/headless-anywhere`. The portal user creates its own screenshot folders; root never creates, opens or reads files in that user's home. Portal details (name, e-mail, room, code) pass from root to the browser through a root-only, per-run file that is deleted when read, and through the process environment. They never appear in the detached unit's command line, its status output or the journal. That was not true of the original scripts. Values you type as options (`--room`, `--name`, `--email`, `--code`, `--psk 'value'`) are, however, in the command line of the `sudo wifi-join ...` you run, which other local users can see while it runs (a second or two), and in your shell history; over `wifi-remote`, also in the remote shell's command line. Put lasting details in `portal.json`, and use `--psk -` for passwords.
- **Wi-Fi passwords:** `--psk -` reads the password from the terminal, so it stays out of your shell history. It asks before taking the lock that switching commands share, so a prompt left unanswered doesn't stop the guard from finishing a pending return; the checks and changes all happen after you type it. NetworkManager stores it root-only in `/etc/NetworkManager/system-connections/`. While the profile is created, it appears briefly in `nmcli`'s command line, visible to local users for that moment; this was accepted as a trade-off. `--psk 'value'` also puts it in your shell history (and, through `wifi-remote`, in the remote shell's command line).
- **Run folders contain personal data.** Screenshots show the forms filled in with your details. They are created 0700 by the portal user. Delete old ones from time to time.
- **MAC address:** `CLONED_MAC=permanent` sends the card's real MAC to every network you join, which makes the machine trackable across networks. That helps portals remember you. `stable` gives each network its own address, untested here. The fallback profile is not touched; NetworkManager's own default applies to it.
- **The config file is executed as root** (sourced). `wifi-join` refuses it unless it is owned by root and not writable by group or others.
- **Confirming a provisional join needs `sudo`.** Only someone who can log in and use sudo on the machine can keep it on a new network.
- **Optional passwordless sudo** for `wifi-join` lets anyone with your account switch networks, create Wi-Fi profiles and confirm joins. It is a convenience, not a requirement.
- **Tailscale** encrypts the path between your laptop and the machine on every network, and nothing from the local network reaches the machine through it unless your Tailscale ACLs allow it.

## Known limitations

- **One Wi-Fi radio:** the machine is on either the hotspot or the target network, never both. Every switch drops sessions that go over Wi-Fi. A second Wi-Fi adapter (one for the hotspot, one for the hotel) would remove that, but it isn't supported.
- **Reboots need the hotspot.** Joined networks never autoconnect, by design. After any reboot, the machine is reachable only once the hotspot is on, and you have to run `wifi-join` again to go back to the hotel network.
- **The guard timer lives until reboot.** After a reboot it starts again with the first join.
- **The guard only checks internet access**, not whether you can reach the machine. Use provisional joins for that.
- **The guard acts only at its checks**, every 2 minutes and not before 6 minutes after the first join. If the worker hangs or dies, a setup, confirmation or test deadline can be overrun by that much, plus 1 minute of grace. The timer asks systemd for 5-second accuracy, but a guard check that is still running (a return attempt takes up to 200 seconds) delays the next one: measure the real interval on your machine.
- **"The fallback network is in range" can be wrong.** `--check` and `wifi-join` read NetworkManager's scan list, which can be stale: in the field test it showed only the connected network until a full scan as root. Treat that line, and the join's warning, as a hint.
- **Command output is parsed in English.** `wifi-join`, the installer and `wifi-remote` run with `LC_ALL=C.UTF-8`, so the system language doesn't matter, but that locale must exist (it does on current Debian and Ubuntu).
- **The guard disables autoconnect on every Wi-Fi profile except the fallback**, including ones you add by hand, every 2 minutes while it runs. Ethernet profiles are never touched.
- **Supported networks:** open networks and WPA/WPA2-Personal (`wpa-psk`) only. Not supported:
  - WPA3-only (SAE)
  - WPA2/3-Enterprise (802.1X, eduroam)
  - hidden SSIDs
- **Portals that can't be automated:**
  - an SMS or e-mail code
  - social-network login
  - payment
  - CAPTCHA
  - a click on a specific image
  - a login that requires an app
  - (by default) a portal that requires marketing consent
- **Heuristic login:** an unusual portal may need a regular-expression tweak. Only one real portal with a form has been solved so far.
- **Target profiles are named after the SSID.** If you already have a profile with that name, it is reused only if it is a Wi-Fi profile for the same SSID on the same interface (its autoconnect is turned off); otherwise `wifi-join` refuses and says which profile to rename or delete. Profiles are then handled by UUID.
- **The connectivity check** uses Google's `generate_204` by default. On networks where that is blocked, set `CHECK_URL` to another URL that answers 204.
- **No IPv6-specific handling** and no proxy support.
- **Ethernet:** if the machine is also on Ethernet, the tool still works (all checks go through the Wi-Fi interface). Your SSH session over Ethernet survives switches, which makes the whole problem easier.
- **`wifi-remote` follows the machine by name.** It assumes the machine keeps its address across networks (an overlay VPN) and that key login works. Without those, `join` ends with "could not verify".

## Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| `wifi-join: cannot read /etc/headless-anywhere/config` | Not installed, or a typo in `HA_CONFIG` | Run `sudo ./install.sh --fallback ...` |
| `... must be owned by root and not writable by group or others` | The config was edited or copied as a normal user | `sudo chown root: /etc/headless-anywhere/config && sudo chmod 644 /etc/headless-anywhere/config` |
| `the fallback network is not safe to rely on, so nothing was changed` | The preflight found problems; they are listed below that line | Fix each one (the messages include the commands), then `sudo wifi-join --check` |
| `psk-flags=1` or `restricted to 'user:...'` | The hotspot profile was created in a desktop session | Run the fix printed, then reboot-test with the hotspot on |
| `the fallback has no saved password` | The profile says the password is stored system-wide, but none is saved | Set it with the command printed (it is never shown) |
| `not confirmed: ...` from `--confirm` | The run is not the current one, its worker stopped, the Wi-Fi is not on its network, or its deadline passed | `wifi-join --result RUN` says what happened; start a new join if needed |
| `--test must be between 1 and 1440 minutes` and similar | Durations are whole minutes in a range (`--confirm-within` 1–120) | Fix the value; nothing was changed |
| `returning: ...; 'X' still holds wlan0, the guard keeps trying` | A return couldn't take the other network down while the hotspot was away | Usually clears at a later guard check. `sudo wifi-join --fallback` once the hotspot is on; `nmcli dev` shows what holds the interface |
| `refused: the fallback failed its checks just before leaving` | The hotspot profile changed after the join was queued | `sudo wifi-join --check`, fix what it lists, join again |
| `not online within 10 min of starting` | Association or the portal stalled | `sudo wifi-join --status RUN` shows where it stopped |
| `install: NOT READY ... Nothing was installed or changed` | The staged version failed its health check | Fix the ERROR lines; the old installation still works |
| `install: ... the update is INCOMPLETE` | A file couldn't be replaced | Run the installer again |
| `autoconnect policy is NOT APPLIED` at the end of the install | You answered no | `sudo wifi-join --enforce`, then `sudo wifi-join --enforce --dry-run` prints nothing |
| `wifi-join --fallback` exits 5 | Back on the hotspot, but an autoconnect setting could not be written | Look at the error above; `sudo wifi-join --enforce` |
| `no Wi-Fi interface managed by NetworkManager` / `not managed by NetworkManager` | netplan or another tool owns the Wi-Fi | [Quick start](#quick-start), step 1 |
| `several Wi-Fi interfaces` | USB Wi-Fi adapter or a virtual interface | Set `WIFI_IFACE` |
| `could not turn off autoconnect on '...'` / `could not apply the autoconnect policy` | NetworkManager refused a change | Look at the error above it; `nmcli con show` |
| `the guard timer did not start` | systemd refused the transient timer | `journalctl -u wifi-join-guard`; `systemctl status wifi-join-guard.timer` |
| `another wifi-join command is running` | A join or `--fallback` is still starting | Wait a moment and try again |
| `the profile called 'X' is for SSID 'Y'` | A profile named like the network, for another network | Rename or delete it (`nmcli con delete uuid ...`) |
| `unknown option ...` / `needs a value` | Typo. Nothing was changed | Fix the command |
| `could not join 'X'` in the log | Wrong password, out of range, WPA3-only or enterprise network | Run again with the right `--psk -`. `nmcli dev wifi list` shows what is in range and its security |
| `portal login failed` | The heuristics didn't get through | See [When a portal defeats it](#when-a-portal-defeats-it) |
| `STOPPED: the portal seems to require agreeing to marketing` | "No" was refused | Look at the screenshots; run again with `--allow-marketing` if you accept |
| `STOPPED: could not untick a marketing opt-in` | The portal re-ticks the box | Same: look at the screenshots, decide, `--allow-marketing` if you accept |
| `--check`: `the browser does not start` | Browser missing, missing libraries (`bundled`), or the sandbox isn't allowed | Read the error lines under it. For the sandbox, see `BROWSER_SANDBOX` in the config |
| `browser start not tested` | `--check` without sudo, as another user | `sudo wifi-join --check` |
| `not confirmed within N min` | Online, but nobody confirmed over SSH: SSH or the VPN may be blocked there, or the laptop gave up | Expected for networks that block management traffic. Try `--no-confirm` only if you can reach the machine another way |
| `wifi-remote: could not verify run ...` (exit 3) | The machine was unreachable over SSH until `WAIT_MIN` ran out | Make sure the hotspot is on and near the machine, then `wifi-remote status` |
| `wifi-remote` keeps asking for a password | Key login isn't set up for `HOST` | `ssh-copy-id`, or an `IdentityFile` in `~/.ssh/config` |
| Not reachable after a reboot | Reboots always come up on the hotspot | Turn the hotspot on. Then `wifi-join` again |
| `NetworkManager is not running` errors at the end of a log | Older logs: the run was stopped by a shutdown or reboot | Harmless. This version skips the switch while the system is stopping |
| `sudo: a terminal is required` from `wifi-remote` | No TTY for the sudo password | Run it from a terminal, or install the sudoers example |
| Your manual Wi-Fi profile stopped autoconnecting | The policy: only the fallback autoconnects | Expected. Use `wifi-join` to join other networks |

Where to look: `sudo wifi-join --status [RUN]`, `/var/log/headless-anywhere/<run>/join.log`, the portal user's run folder (`portal.log`, `step*.png`), `journalctl -u wifi-join -u wifi-join-guard`, and `nmcli dev wifi list`.

## Tested versus untested

### What was tested with the original scripts (EVO-X3, Ubuntu 26.04.1, Dec 5–8, 2026)

These results come from the session logs; see DESIGN_NOTES.md.

| Behaviour | Result |
|---|---|
| Hotspot as the only autoconnect profile; hotel profiles manual-only with a permanent MAC | Used throughout. After reboots, the machine came back on the hotspot every time it was on |
| Large hotel chain's open guest network, welcome page without a form | Online without filling anything (joined by hand with `nmcli`, before `wifi-join` existed) |
| Hotel network with an Aruba gateway and a hosted e-mail, name and room form plus a marketing question | First attempt failed (pop-up link loop) and **fell back to the hotspot by itself**. After the fix, online in ~30 s with marketing declined |
| Re-joining the same hotel network later | Online without a form (`no portal: already online`, and once directly on the hotel's home page) |
| Guard timer | Faked "offline" (check URL pointed at a closed local port) while on the hotel network: the guard switched back to the hotspot |
| Laptop controller (`evo-wifi join/phone/status/deploy`, the original of `wifi-remote`) | Used several times |
| Options validated before detaching | Tested with a mistyped option after it had silently failed three times |
| Running as a transient unit through SSH drops | Used every time |

### Field test of this repository (EVO-X3, Dec 8, 2026)

A supervised test on the original machine, over Tailscale, with the phone hotspot as the fallback and a hotel WPA2/WPA3 network without a captive portal as the target. Version tested: the code as of the third review (`bin/wifi-join` SHA-256 `94ccb7043b69374c...`, `lib/portal_login.py` `746e172ec90fa5ac...`). The fixes from the fourth and fifth reviews came after it, so the current `bin/wifi-join` and `install.sh` differ from the tested ones and those fixes are tested with the fakes only (`lib/portal_login.py` is unchanged). `sha256sum /usr/local/sbin/wifi-join` shows which version a machine has.

| Test | Result |
|---|---|
| Automated tests, run on the machine (bash 5.3, Python 3.14) | All passed |
| `install.sh --fallback HOTSPOT --user OWNER --yes`, with the original scripts' join stopped first | Passed. The staged check started Google Chrome 158 with its sandbox as the portal user and confirmed the hotspot's password is saved system-wide. The policy was already in place, so nothing changed |
| `tests/portal-dry-run.sh`, all four cases, real Chrome | All passed |
| The phone stopped broadcasting the hotspot for about 1 h 45 min (not planned) | The machine was offline, as designed. NetworkManager reconnected the hotspot by itself when it came back; SSH over Tailscale worked about a minute later |
| `wifi-join TARGET --test 4 --confirm-within 4` | `online` 12–18 s after starting (no portal). `--confirm` over SSH on the target worked. At the end of the test time it switched back in 9 s; SSH over Tailscale was down for under 15 s |
| `wifi-join TARGET --confirm-within 2`, not confirmed | `online` at +18 s, back on the hotspot at +159 s: `not confirmed within 2 min ...; back on the fallback` |
| A late `--confirm` for that run, from the hotspot | Refused, exit 3 |
| `wifi-join TARGET --confirm-within 5`, confirmed | Stayed on the target; guard timer active with 5-second accuracy; status files mode 644, run records root-only |

Not covered by that test: a real captive portal, a wrong password, a reboot, the failure and stall cases below, and `wifi-remote` (sudo on the machine asks for a password, which needs a terminal). One finding: NetworkManager's scan list was stale (see [Known limitations](#known-limitations)).

### What is new in this repository and only tested offline

The [field test above](#field-test-of-this-repository-evo-x3-dec-8-2026) ran part of this repository on the real machine, once each: the configuration file, one install (staging, the health check with a browser start, the policy already in place), the fallback preflight, provisional joins settled by a live worker (confirmed, expired, a late `--confirm` refused), a timed return (`--test`), the guard timer's accuracy and the status file modes. Everything below was tested only with the automated tests (`tests/`, fake NetworkManager and systemd) and a real browser against the fake portal, never on real hardware:

- the uninstaller; the installer applying, declining or failing a policy, a new `--fallback`, failed file replacements and its refusals
- the fallback preflight's refusals (a hotspot profile that is missing, duplicated, restricted to a user, bound to another interface or without a saved password; an unmanaged or unavailable interface)
- checked autoconnect writes; refusing to leave without the guard; the guard using the same config
- time-bounded activations (`nmcli --wait`), taking a failed network down so the hotspot can autoconnect, the unit's stop deadline
- the lock, per-run request files and run names, `--result`, profiles handled by UUID with an SSID check
- `--confirm` refusing a dead worker's run, another run, or a run on another network; the guard enforcing the recorded deadlines when the worker is dead or hung
- whole-minute durations read as decimal, with ranges; a check that the hotspot password is actually saved; checked profile listing; `--enforce --dry-run`; the installer's single set of settings
- a setup deadline recorded before switching and enforced by the guard; returns retried while another profile holds the interface; the worker's own preflight just before leaving; a public status readable whatever the umask; very long durations; untranslated `nmcli` output
- after the field test (fourth review): a pending return kept when its replacement fails to start, and taken over only by a started worker; an unreadable Wi-Fi state never ending a return; the setup deadline decided from the published state alone; the installer's lock, stopped guard timer and kept config when a new fallback is declined
- after the fifth review: the installer checking again, under its lock, for a return that became pending while its prompt waited (it then installs nothing and leaves the guard running); `--psk -` asking before taking the lock; the installer's final policy check failing when the check itself fails
- root-only logs in `/var/log`, the portal user writing its own files, the browser sandbox setting, the browser start in `--check`
- one connectivity check (Wi-Fi interface, no redirects) shared with the portal script
- consent: unticking pre-ticked opt-ins and verifying them before submitting, stopping instead of agreeing, `--allow-marketing`
- `--psk -`, `--psk` updating an existing profile, portal details passed through the environment
- skipping the switch during shutdown
- the DOM-click fallback for hidden checkboxes; the configurable browser and its real version in the user agent
- `wifi-remote`: run outcomes, authenticated polling with an elapsed-time deadline, provisional confirmation, comment-tolerant config

### Field tests still to run

On the real machine, with a recovery path, run each case and record **the active profile, whether SSH works, and the time to recover**:

1. A reboot with the hotspot on.
2. A wrong Wi-Fi password.
3. A failed portal login (for example a portal that wants a value you didn't pass).
4. A guest network with internet but SSH or the VPN blocked, joined with `--confirm-within`.
5. `sudo systemctl stop wifi-join` and `sudo wifi-join --fallback` while joined, over an SSH session on that network.
6. The hotspot turned off before a join fails, then turned on again.
7. `BROWSER_SANDBOX=yes` with a dedicated portal user, on a real portal.
8. `wifi-remote join` end to end, including a run that ends back on the hotspot, and one timed return (`--test`).
9. Kill the worker during an unconfirmed online join (`sudo systemctl kill -s KILL wifi-join`): the guard should return the machine to the hotspot and record a result.
10. Reconnect on the hotspot after a join failed or timed out, and run `sudo wifi-join --confirm RUN`: it must be refused. *(Done once in the field test, after an unconfirmed join: refused.)*
11. A worker stalled after associating, before it reports `online` (for example `sudo systemctl kill -s STOP wifi-join` while the portal login runs): the guard should return the machine once the setup deadline has passed, even if the network has internet.
12. A return where bringing up the hotspot and taking the target down both fail once (hotspot off, then on again): the run should show `returning: ...` and end on the hotspot at a later guard check.
13. A new join that fails to start (for example `systemd-run` refused) while a return is `returning`: the old return must stay pending and finish at a later guard check.
14. NetworkManager briefly unable to answer (for example `sudo systemctl restart NetworkManager` during a return): the run must stay `returning` until the hotspot or a disconnected interface is seen.
15. A worker interrupted between recording its deadlines and publishing `online` (`sudo systemctl kill -s STOP wifi-join` at that moment, hard to time): the guard must still return it after the setup deadline.
16. `sudo ./install.sh --fallback OTHER` declined, with a guard timer running: the old hotspot must stay the only autoconnect profile.

Most useful first, according to the fifth review: 1 (reboot), 2 (wrong password), 9 (a provisional worker killed while the guest network has internet), 8 (`wifi-remote` from the laptop, if it is the normal control path) and 3 or 7 (a real captive portal end to end: until one passes, this version can't claim to handle portals on real hardware).

Record the exact version tested (`sha256sum /usr/local/sbin/wifi-join`).

For each, record the active profile (`nmcli -g GENERAL.CONNECTION dev show IFACE`), the management path you used (Tailscale, LAN), the run's final `wifi-join --result`, the time until SSH worked again, and the real interval between guard checks (`journalctl -u wifi-join-guard`): systemd can delay timer firings, and doesn't start a guard check while the previous one is still running.

Run these with a monitor and keyboard connected, and with Ethernet unplugged: SSH over Ethernet shows nothing about management over Wi-Fi.

### Never tested, in either version

- `--psk` against a real WPA network
- `--code` and `--last-name` on a real portal
- the watch loop's portal retry on a real network
- `BROWSER=bundled` or a Chromium path
- ARM machines, other distributions, macOS for `wifi-remote`
- `CLONED_MAC=stable`
- iPhone hotspots
- Ubuntu Server switched to NetworkManager with netplan
- network or profile names containing `:` or `\` (handled in the code, never tried)

### Automated tests in this repository

Safe to run anywhere, as a normal user:

```sh
tests/test_wifi_join.sh                   # 215 checks: wifi-join against a fake nmcli/systemctl/curl/tailscale
tests/test_wifi_remote.sh                 # 39 checks: wifi-remote against a fake ssh
tests/test_install.sh                     # 43 checks: install.sh into a temporary folder, fake python3/pip
python3 tests/test_portal_heuristics.py   # 25 checks: fields, buttons, consent, profile loading
tests/portal-dry-run.sh [--reject-no [--allow-marketing] | --sticky-opt-in]   # needs install.sh: real browser vs. the local fake portal
```

The fakes record what the scripts ask NetworkManager and systemd to do and simulate the results. They show the scripts' decisions; they can't show that recovery works on real hardware.

## Uninstalling

```sh
sudo wifi-join --fallback       # if a join is active; the uninstaller refuses otherwise
sudo ./uninstall.sh             # removes the scripts, the venv, and stops the guard timer
sudo ./uninstall.sh --purge     # also /etc/headless-anywhere, the logs, portal.json and the screenshots
```

NetworkManager profiles are left exactly as they are. The hotspot keeps autoconnecting, and other Wi-Fi profiles keep `autoconnect no`. The uninstaller prints the commands that turn autoconnect back on for the profiles that had it before the first install (from `/etc/headless-anywhere/autoconnect-before`), for example:

```sh
sudo nmcli con modify uuid 0b0e0f3a-... connection.autoconnect yes   # Home
```

Delete networks you no longer need with `sudo nmcli con delete "NAME"`.

## Repository layout

```
bin/wifi-join             runs on the machine (installed to /usr/local/sbin)
bin/wifi-remote           runs on your laptop
lib/portal_login.py       headless captive-portal login (installed to /usr/local/lib/headless-anywhere)
install.sh, uninstall.sh  on the machine, with sudo
requirements.txt          Playwright for the venv
examples/                 config.example, portal.json.example, remote.conf.example, sudoers.example
tests/                    automated tests, mocks, fake portal and dry run
DESIGN_NOTES.md           history, decisions, trade-offs, open questions
```

## License

MIT. See [LICENSE](LICENSE).
