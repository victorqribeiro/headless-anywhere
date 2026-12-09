# headless-anywhere

![My headless workstation in a hotel room](docs/setup.jpg)

*Where it all started: a hotel desk, a headless AI workstation and a laptop.*

**No monitor. No keyboard. New Wi-Fi every night.**

Take your headless Linux machine on the road and get it online from your laptop — even when the hotel's Wi-Fi has a login page. Your phone's hotspot is its way home.

## An AI workstation walks into a hotel...

I was travelling around the US when I found a Cyber Monday deal on a GMKtec EVO-X3 with 128 GB of RAM at Micro Center. An hour-long Uber ride later, I had a ridiculously capable little AI workstation and absolutely no way to use it: no monitor, no keyboard.

A friend lent me both for the initial setup. After that, I wanted to travel with just the box, my laptop and my phone. SSH over Tailscale got me surprisingly far, until I started downloading 100 GB language models over mobile data.

The solution? Make my phone's hotspot the one network the machine always knows how to come back to. Then teach the machine to leave it, join hotel Wi-Fi, log itself in and find its way back if things go wrong.

The first time a captive portal defeated my script, it came back to the hotspot. A bug had accidentally demonstrated why the idea worked.

## How it works

```mermaid
flowchart TD
    A["Phone hotspot — default at boot"] --> B["Laptop sends join command over SSH"]
    B --> C["Detached systemd job joins guest Wi-Fi"]
    C --> D{"Internet available?"}
    D -->|No| E["Headless browser handles portal"]
    E --> F{"Login successful?"}
    F -->|Yes| G{"SSH confirmation received?"}
    D -->|Yes| G
    G -->|Yes| H["Stay online and monitor connection"]
    G -->|No / timeout| A
    F -->|No| A
    H -->|Failure / test ends / reboot| A
```

The clever bit is that **the SSH connection is allowed to die**. The job keeps running on the machine, not the laptop. An independent systemd guard helps recover failed or stalled switches. Only the hotspot autoconnects; no custom service is needed at boot. The diagram shows a provisional join (the laptop helper's default).

## Get started

You'll need Linux with systemd, NetworkManager managing Wi-Fi, Bash, Python 3.9+, a Chromium-based browser and a phone hotspot. For laptop control, use SSH keys and a stable address across networks (I use [Tailscale](https://tailscale.com/)).

> **Keep a working monitor/keyboard or Ethernet connection during setup.** This changes the autoconnect policy for all Wi-Fi profiles. Recovery is not guaranteed; test it before taking the machine on the road.

### 1. Prepare the headless machine

On Debian/Ubuntu, from the console, turn on your hotspot and run:

```sh
sudo apt install network-manager openssh-server curl python3-venv git wget
sudo systemctl enable --now ssh
nmcli -f DEVICE,TYPE,STATE dev
sudo nmcli --ask device wifi connect "PhoneSSID" name "My Phone Hotspot"
```

Replace the example SSID with your phone's. Skip creating the profile if you already have one that works without a user logging in. Keep its name and password fixed. The Wi-Fi interface must be managed by NetworkManager; see the [setup guide](GUIDE.md#quick-start) if it is not.

Set up Tailscale (or an equivalent overlay VPN) on both devices. From the laptop, copy your SSH key to the machine and verify that the stable address works:

```sh
ssh-copy-id user@machine-name
ssh user@machine-name
```

Replace `user@machine-name` with your actual SSH destination. Make sure it works after reboot, without manual disk unlock or login.

### 2. Install

On the machine (Chrome commands below are for x86-64):

```sh
wget https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
sudo apt install ./google-chrome-stable_current_amd64.deb
sudo useradd --create-home --shell /usr/sbin/nologin ha-portal

git clone https://github.com/victorqribeiro/headless-anywhere.git
cd headless-anywhere
sudo ./install.sh --fallback "My Phone Hotspot" --user ha-portal
sudo wifi-join --check
sudo wifi-join --enforce --dry-run
```

Use the hotspot's **NetworkManager profile name**, not necessarily its SSID. Review and accept the installer's autoconnect changes. The final check must succeed with no changes left to apply. The installer creates its own Playwright environment. For another browser or architecture, see [installation options](GUIDE.md#installation).

### 3. From your laptop

Clone the repository on your laptop too. Create the config and set `HOST` to your SSH destination:

```sh
mkdir -p ~/.config/headless-anywhere
cp examples/remote.conf.example ~/.config/headless-anywhere/remote.conf
nano ~/.config/headless-anywhere/remote.conf

bin/wifi-remote check
bin/wifi-remote join "Hotel Guest" --test 5
```

The helper waits for the machine to come back over authenticated SSH and confirms the join. Test mode returns to the hotspot five minutes after going online. For a password-protected network, add `--psk -` to enter its password interactively.

**Before travelling:** reboot with the hotspot on, verify SSH and `wifi-join --on-fallback`, test a successful join and an intentionally failed join using a disposable profile. Verify the machine returns to the hotspot. Test Wi-Fi without Ethernet masking failures (keep the console attached). Follow the [full validation checklist](GUIDE.md#quick-start), including the laptop helper and remaining [field tests](GUIDE.md#field-tests-still-to-run).

## A few useful commands

From the laptop, in the repository:

```sh
bin/wifi-remote join "Cafe WiFi" --psk -
bin/wifi-remote join "Hotel Guest" --room 1234 --last-name Example
bin/wifi-remote join "Airport WiFi" --code EXAMPLE
bin/wifi-remote status
bin/wifi-remote fallback
```

Or directly on the headless machine:

```sh
sudo wifi-join "Hotel Guest" --confirm-within 10
# Reconnect over SSH and substitute the RUN identifier it printed:
wifi-join --result RUN
sudo wifi-join --confirm RUN
sudo wifi-join --status
sudo wifi-join --fallback
```

For portals asking for your name or email, use `--name` / `--email` or edit the private [portal.json](GUIDE.md#portaljson-machine-portal-user). The browser fills common forms and saves screenshots for debugging. Recognized marketing opt-ins are declined by default; unusual portals may need changes.

## A few ground rules

- Keep the hotspot available for recovery and every reboot. Guest networks never autoconnect. Internet access alone is not proof that SSH works, so use provisional joins.
- Open and WPA/WPA2-Personal networks are supported. WPA3-only, enterprise Wi-Fi, hidden networks, CAPTCHAs and interactive verification are not.
- Public Wi-Fi is untrusted: restrict incoming traffic, prefer SSH keys and run the browser as a dedicated user with its sandbox enabled. Portal automation can accept terms, ignores certificate errors and may submit details to a fake portal. Never give it account passwords; screenshots may contain personal data. Read the [security notes](GUIDE.md#security-considerations).

**Status:** early preview. The original scripts worked on my EVO-X3, including a real captive portal. The generalized version passed a supervised field test covering installation, browser dry runs, successful and unconfirmed joins, and hotspot recovery. Later review fixes and the laptop helper have been tested with mocks; the current version still needs more hardware testing. [Test coverage](GUIDE.md#tested-versus-untested).

## The rest of the story

- [Detailed guide](GUIDE.md) — setup, configuration, recovery, troubleshooting, tests and uninstalling.
- [Design notes](DESIGN_NOTES.md) — the experiments, mistakes and engineering decisions behind the project.

I built this for an AI workstation, but there's nothing AI-specific about it. If you're travelling with a mini PC, a Linux server or another little computer that doesn't have a screen, I hope it comes in handy.

[MIT License](LICENSE).
