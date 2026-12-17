# Design notes: how headless-anywhere came to be

Source material for the public README. It keeps the details that the generalized code and README smooth over.

## How to read this document

Every statement of history is tagged with its source:

- **[D]** documented in a written record from the time: the project notes kept on the author's laptop, the assistant's memory notes, the conversation transcripts of the sessions that built the scripts, or the original scripts. The record and date follow when useful, for example [D, session 2026-12-06].
- **[R]** the author's recollection, as given when this repository was prepared. It is not in any earlier record and has not been checked.
- **[I]** an inference by whoever prepared this document from the records. It is plausible but not verified.

All dates are in December 2026. Times are given only where the order of events matters; they are approximate and in the machine's local clock.

Personal identifiers have been left out on purpose: names, e-mail, room numbers, IP and MAC addresses, account names, and hotel names and cities. The hotels are described by their network equipment and portal vendors. The hotspot's radio settings are retained for technical context.

---

## 1. Original motivation

- [R] While travelling across the United States, the author found a Cyber Monday deal at Micro Center for a GMKtec EVO-X3 with 128 GB of RAM, and took an Uber about an hour each way to buy it.
- [R] The author was travelling without a monitor or keyboard, and borrowed them from a friend for the initial setup. After that, the machine was meant to run completely headless.
- [R] The goal was to carry a powerful local AI workstation between places and hotels.
- [D, notes 2026-12-05] The machine is an AMD Ryzen AI MAX+ 395 ("Strix Halo") with a Radeon 8060S integrated GPU and 128 GB of LPDDR5X-8000 shared between CPU and GPU. It is meant as a large-language-model server (llama.cpp, models of 60+ GB) and later also ran an image-generation UI. It has a MediaTek MT7925 Wi-Fi 7 card (`mt7925e`) and a 2.5 GbE port that was unplugged during the whole period.
- [D, notes 2026-12-05] The OS was installed on 2026-12-05 from the author's own customized Ubuntu 26.04 ISO, built for another laptop. Root and `/home` are LUKS2-encrypted, and root unlocks automatically through clevis and the TPM2 (PCR 7).
- [R] The phone's Wi-Fi hotspot became the predictable network for SSH from the laptop.
- [D, notes 2026-12-05] On the first documented day, the machine was on Wi-Fi to the phone hotspot: an Android phone broadcasting on 2.4 GHz, channel 1, 20 MHz, with a link rate of about 150–260 Mbit/s. It was reachable over **Tailscale**: the laptop was added to the tailnet that morning, and the machine was already in it. The notes recorded "2.4 GHz Wi-Fi to a phone" as a limitation: "downloading 100 GB models over this takes hours".
- [I] Two needs pulled in opposite directions. Reachability needs a network that is always the same (the hotspot). Bulk downloads need a network that is fast and not metered (the hotel). The tool exists to move between them safely.

- [R] During the borrowed-monitor setup, the author made the hotspot the default connection, enabled SSH with password login (so the machine could be reached even from a device without the key), and set up Tailscale.
- [R] SSH went over Tailscale from the start; SSH over the hotspot's LAN was not used.

**Unknown:** how long the borrowed setup lasted.

## 2. Chronology

### Day 1 (Dec 5): the first hotel, and the rule

- [D, session Dec 5] The author asked the assistant to put the machine on a hotel's Wi-Fi (a large hotel chain's open guest network). The request included the room number and surname for its login, and an explicit rule. In the author's words: "dont mark that network as autoconnect cause I dont have a monitor or a keyboard to connect manually, the machine is set to autoconnect to my phones wifi which I have full control over. [The phone] should always be the default connection in case I need to ssh in".
- [D] First NetworkManager changes, made by hand with `nmcli`:
  - The hotspot profile got `autoconnect yes`, **priority 100** (it was 0) and **`autoconnect-retries 0`** (retry forever).
  - The hotel profile was created with `autoconnect no`, priority **-100**, and **`cloned-mac-address permanent`**.
- [D] A **probe script** ran as a transient systemd unit (`systemd-run`) so that it would survive the SSH session dropping. It joined the hotel network for about 2 minutes, fetched `http://neverssl.com/`, Google's `generate_204` and Firefox's `detectportal` page with `curl`, and saved headers and bodies. A shell `trap` then brought the hotspot back on exit. This "try, record, always come back" shape is the ancestor of `wifi-join`.
- [D] Result: **Tailscale stayed up on the hotel network.** That network let traffic through without a login (the gateway pointed to a GlobalSuite welcome page). To see the portal exactly as the machine saw it, the assistant opened an SSH SOCKS proxy (`ssh -D`) through the machine and loaded the page in a headless Chromium on the laptop. It was a "welcome, your stay starts here" page with **no form**. The room number and surname were never typed anywhere.
- [D] A **watchdog** was written: every 30 s while on the hotel network, check `generate_204`; after 3 failures (~90 s), switch to the hotspot. It ran as a transient unit. Installing it as an enabled boot-time service was **blocked by the assistant's permission system**. The workaround was to rely on the fact that after a reboot the machine returns to the hotspot anyway, so no watchdog is needed then.
- [D, Dec 5–6] Big model downloads ran over the hotel Wi-Fi at about 2.2–2.4 MB/s. The download script **paused whenever the active connection was the hotspot** (it checked the active connection's name), to save mobile data.

### Day 2 (Dec 6): a real captive portal, and `wifi-join`

- [D, session Dec 6] At a different hotel, the author asked for the machine to be put on its network, "you might need to auth with a browser", with e-mail, name and room.
- [D] The probe showed an **Aruba** controller. Every HTTP request got a one-second meta-refresh to the same URL with `?cmd=redirect&arubalp=…`, which led to a hosted portal (`wiacom.ai`) asking for e-mail, name and room number, followed by "Do you agree with the Marketing & Cookies Policies?" with **Yes / No** buttons.
- [D] **LAN test:** the laptop was on the same hotel network. It saw the machine in its ARP table and could ping it, but **TCP port 22 timed out**. The machine's firewall allowed port 22, so the network was blocking TCP between guests before login [I: client isolation that lets ICMP through]. Conclusion recorded at the time: before portal login "the only way in is Tailscale after login, or a fallback to [the hotspot]".
- [I] That is the key constraint of the whole design. A machine stuck behind a portal can't be reached, so it has to log itself in, unattended.
- [D] Google Chrome was already installed on the machine (from the custom ISO), so the assistant used it headless through **Playwright for Python** in its own venv (installed with `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`, launched with `channel="chrome"`), instead of installing a second browser. `python3-venv` was installed with apt.
- [D] `portal_login.py` and `wifi-join` were written together. Before going live, they were **dry-run against a fake portal page on the machine, with the internet check stubbed**.
- [D] **First live run failed.** The log shows the same click on every step: `click: a 'Do you agree with the Marketing & Cookies Policies?'`. That link only opened the policy pop-up (`data-bs-toggle="modal"`). After 8 steps the script gave up, logged "portal login failed", and **`wifi-join` put the machine back on the hotspot by itself**. This tested the fallback by accident.
- [D] The assistant copied the saved `step01.html` to the laptop and read the markup. The Yes and No answers were `<a class="submit …" data-marketing="1|0">` links under the question. Fixes:
  - Skip links that open pop-ups (`data-toggle`/`data-bs-toggle`) and link texts ending in "?".
  - Give every button the text of its surrounding block (`ctx`), so a bare "Yes" or "No" can be read in context. The first version took 3 parent levels. It was quickly changed to "the nearest ancestor with at least 30 more characters than the button".
  - Prefer **"No" when the context is about marketing**, scored above everything. "Yes" in that context scores lower than a plain Yes, so it is chosen only once "No" has been skipped.
  - Never click the same (page URL, button text) more than twice.
  - Count CSS classes such as `submit`, `btn-primary`, `login` and `connect` as signals.
- [D] Checked offline against the saved page: the new rules picked "No". **Second live run: online in about 30 seconds.** The portal went from its welcome page ("PROCEED TO LOGIN") to the form, the form was filled, and "No" was clicked. The author was told that marketing had been declined.
- [D] Later the same evening the author wrote: "let save the script in this folder as well so we can connect from evo or from this laptop. **it is imperative that the default network never changes**, cause I dont have a keybaord or monitor, if I cant ssh in evo we are locked out".
- [D] Hardening that followed:
  - **`ensure_default`** on every run: restore the hotspot to autoconnect yes and priority 100, and switch autoconnect off on every other Wi-Fi profile.
  - Refuse the hotspot as a target.
  - An **independent guard**: a transient timer, `--on-active=6min --on-unit-active=2min`. If the machine is off the hotspot and offline, it switches back after 4 checks while `wifi-join` runs (~8 min) or 2 checks if `wifi-join` is gone (~4 min). Its state is a counter file in `/run`.
  - **`evo-wifi`**, a laptop controller (`join`, `phone`, `status`, `deploy`). It fed the SSH and sudo password through `SSH_ASKPASS` and `sudo -S` from a local file without printing it, reused one connection with ControlMaster, and used ServerAlive (5 s × 3) so a dead session ends in about 15 s. After a switch it polled TCP port 22 for up to 12 minutes. `deploy` installed through a temporary name and an atomic `mv`, so a running `wifi-join` keeps its old copy.
- [D] The guard was **tested for real**. While on the hotel network, it was run with the check URL pointed at a closed local port (`WIFI_JOIN_CHECK=http://127.0.0.1:9/`): 4 "offline" checks, then "going back". Then the full laptop path (`evo-wifi join`) rejoined the hotel network.
- [D] The author then turned the hotspot off, and the rest of a ~109 GB model download continued over the hotel network at about 20 MiB/s, as a systemd unit independent of any SSH session.

### Day 3 (Dec 7): silent failures, reboots and shutdown noise

- [D, session Dec 7] The author ran `./evo-wifi join … --name … --email …` three times. Nothing happened, and the output showed the previous day's log.
  - Cause: `wifi-join` didn't support `--name`/`--email`, and it only parsed options **after** detaching into the background. So each run died in the unit with "unknown option" while the terminal said "started". `evo-wifi` then waited and printed stale status.
  - Fixes: add `--name`/`--email` (the first word of `--name` also fills first-name fields); **validate options before detaching**; make `evo-wifi` stop when `wifi-join` refuses (any exit code other than 0 or 255, where 255 is ssh's code for the dropped session).
  - Tested with a deliberately mistyped `--nmae`: it failed in about 6 s.
- [D] The real join then went **online 4 seconds after associating**. The portal's first page was already the hotel's own website. [I] The portal probably remembered the MAC address from the previous day, which is the point of `cloned-mac-address permanent`.
- [D] The log of an earlier run ended with "Error: NetworkManager is not running" (five times). That run had been stopped by a `sudo poweroff` from the laptop, and its cleanup tried to switch to the hotspot while the system was shutting down. A later run ended the same way at a **planned reboot** during the GPU-memory work [D, session Dec 7]. Harmless, but it looked like a fault. The public version skips the switch while the system is stopping.
- [D, session Dec 7] **"Every reboot needs your phone hotspot on."** After one reboot, the machine was offline until the hotspot appeared about five minutes later, because the hotel profiles don't autoconnect. Later reboots were done only after the author confirmed the hotspot was on, and the machine was back on Tailscale in about 75–140 s. The encrypted root unlocked by itself each time; the TPM measurement it uses doesn't include firmware settings.
- [D] SSH timeouts the same afternoon were the phone being carried out of range (`ssid-not-found`). The machine reconnected by itself about nine minutes later, when the phone came back.

### Day 4 (Dec 8): a password-only network

- [D, session Dec 8] The author was at a new hotel whose Wi-Fi had only an SSID and a password (no portal), and asked whether `evo-wifi deploy` pushed networks. It doesn't; it copies the scripts.
- [D] The answer pointed to `join … --psk … --test 5`. It also noted a **limitation**: `--psk` was used only when creating a profile, so a mistyped password could not be corrected by running `join` again. The fix was offered but not made in that session. Whether that join was then run is not recorded there.
- [R] The author ran that join with `wifi-join`, and it worked.

### Dec 8: generalization (this repository)

See [section 8](#8-what-changed-in-the-public-version).

## 3. Interesting technical challenges

1. **The captive-portal lockout loop.**
   - Through a portal, the machine is unreachable: no internet means no Tailscale, and client isolation means no LAN either.
   - From the hotspot, the portal is unreachable.
   - So the login must happen on the machine, unattended, by a program that has never seen the portal.
2. **Leaving the only network you are connected through.** A single radio means every switch kills the controlling session. Everything that happens after the switch has to be decided before it and run detached (`systemd-run`). The only feedback channel is a log you can read once you are back.
3. **Proving it comes back.** The fallback was proven three ways: by accident (the first portal failure), deliberately (the guard test with a dead check URL), and through reboots that came back on the hotspot.
4. **Portal heuristics without per-portal code.** The concrete failure was a marketing question rendered as a link that opens a modal, whose answers are links outside any form. Generic "find the submit button" logic clicks the wrong thing forever.
5. **Errors you can't see.** Options parsed after detaching produced failures that only existed in a journal on the other side of a dropped connection. The fix is a design rule: validate everything while the user is still connected.
6. **Not trusting a stated rule.** "The hotspot must stay the default" began as a request to the assistant and became code that re-asserts it every two minutes. It covers profiles changed by hand, by other tools, or by the user's own mistakes.

## 4. Approaches that did not work, or were dropped

| Approach | What happened | Why it was dropped |
|---|---|---|
| Probing the portal with `curl` from the machine (Day 1–2) | Good for seeing redirects (GlobalSuite, Aruba meta refresh) | Can't run the JavaScript forms. It stayed as a diagnostic step and was replaced by a real browser |
| Viewing the portal from the laptop through an SSH SOCKS proxy over the machine (Day 1) | Worked on the first hotel network, because that network let traffic through | Can't work on a real portal network: before login, nothing reaches the machine |
| Reaching the machine over the hotel LAN (Day 2) | ARP and ping worked, TCP 22 timed out | Guest isolation before login [I] |
| A persistent watchdog service enabled at boot (Day 1) | Installing it was blocked by the assistant's permission system | Later judged unnecessary and riskier: after a reboot only the hotspot autoconnects, so there is nothing to watch. "Nothing at boot" became a principle |
| Treating "keep the hotspot as default" as a rule to follow (Day 1–2) | Worked while people remembered | Replaced by enforcement in code after the author stressed the lockout risk |
| Clicking the highest-scoring visible link (first portal run) | Clicked the policy question 8 times | Context-aware scoring, modal and question skipping, retry limit |
| Parsing options inside the detached unit | Three silent failures | Validate before detaching |
| `--psk` only at profile creation | A wrong password couldn't be fixed by re-running | Fixed in the public version: a given `--psk` updates the profile |

## 5. Important discoveries

- [D] Tailscale works on some hotel networks without any login (Day 1) and on none behind an active portal (Day 2).
- [D] Pre-login guest networks can pass ICMP but block TCP between devices, so a successful ping proves nothing about SSH.
- [D] The Aruba portal intercepts **any** plain-HTTP request with a meta refresh. That is why the browser starts at `http://neverssl.com/` and why Chrome's automatic HTTPS upgrade is disabled (`--disable-features=HttpsUpgrades`). Since Chrome 159, HTTPS-First "balanced" mode is on by default and, with upgrades off, blocks every HTTP page (`net::ERR_BLOCKED_BY_CLIENT`), so `HttpsFirstBalancedMode` and `HttpsFirstBalancedModeAutoEnable` are disabled too.
- [D] Portal forms are built from links and pop-ups as often as from `<form>` and `<button>`. Some checkboxes hide the real input behind a styled label. The original code accepted these if the label was visible.
  - [D, Dec 8, fake-portal test] If that hidden input has zero size, Playwright cannot tick it even with `force=True` ("element is outside of the viewport"). The public version falls back to a DOM `click()`.
- [D] A headless machine's hotspot profile has hidden requirements. The original sessions explicitly checked `connection.permissions` on the hotspot profile on Day 1. The public `--check` also verifies that the password is stored system-wide (`psk-flags 0`). [I] A profile created in a desktop session often keeps its secret in the user's keyring, which isn't available at boot without a login.
- [D] NetworkManager's `autoconnect-retries` defaults to a limited number of attempts. The hotspot was set to `0` (forever) on Day 1, so a hotspot that disappears for a while is still retried. The original `ensure_default` didn't enforce that setting; the public version does.
- [D] Reboots always come back on the hotspot, by design, so the hotspot must be on before any planned reboot. This became a standing rule in the GPU-memory work.
- [D] A 2.4 GHz, 20 MHz phone hotspot was enough for control, and far too slow and metered for 100 GB downloads. On the hotel networks, observed speeds were ~2.3 MB/s (first) and ~20 MiB/s (second).

## 6. Design decisions and trade-offs

| Decision | Benefit | Cost |
|---|---|---|
| One autoconnect profile (the fallback), everything else manual | A reboot or a lost network always ends on a known network | Reboots need the hotspot, and you re-join the hotel network by hand after each one |
| Transient `systemd-run` units, nothing enabled at boot | Survives SSH drops, stoppable, leaves no trace after reboot, can't break boot | The guard must be restarted after reboots (it is, by the next join) |
| An independent guard with long, conservative thresholds (6 min start, 2 min interval, 4 or 2 checks) | Catches a crashed or hung `wifi-join` without racing it | By the timer settings (not measured), up to ~12 minutes offline before the fallback |
| `wifi-join`'s own watch: 30 s checks, portal retry at 3, give up at 5 | Recovers from portal session expiry without leaving | Short outages of ~2.5 min also cause a fallback |
| Headless real browser plus heuristics, with screenshots | Works on unseen portals; failures can be debugged after the fact | A heavy dependency (Playwright plus Chrome); heuristics need tuning |
| Reuse the system Google Chrome (no Playwright browser download) | Nothing extra to install on the original machine | x86-64 only. Hence the `BROWSER` setting in the public version |
| Decline marketing; the original accepted "Yes" if "No" failed | Gets online without signing you up, where possible | Could still opt you in. The public version stops instead, unless `--allow-marketing` is given (section 8) |
| `cloned-mac-address permanent` on joined networks | Portals recognize the device on re-join | Trackable across networks. `CLONED_MAC=stable` is offered, untested |
| Profiles named after the SSID | Simple, readable | Name collisions. The original also broke on SSIDs with `:` in `nmcli`'s terse output; the public version checks the SSID and works by UUID, untested with such names |
| Browser as an unprivileged user via `runuser` | A compromised browser isn't root | Two privilege levels to manage |
| Laptop controller that waits for the machine (the original: the SSH port; now: authenticated SSH and the run's result) | Single-command switches from the laptop | Needs an address that survives the switch (Tailscale), and now key login |
| Provisional joins, confirmed over SSH (public version) | Catches networks that pass the internet check but block management | A join can be undone because the laptop gave up, not the network |

## 7. What makes this different from an ordinary Wi-Fi script

- It is designed around **the moment the controlling connection disappears**: decide everything first, detach, and always converge on a known state.
- Its safety comes from **NetworkManager's own autoconnect policy**, enforced continuously, rather than from a custom daemon that would itself need to be trusted at boot.
- It has **two independent recovery paths** (the job's own error handling, and an external guard), and both were exercised on real networks.
- It **logs in to captive portals itself**, which a headless machine has no other way to do, and it treats marketing questions as something to decline.
- It was built **in the field**, on real hotel networks, in a few days, with an AI assistant doing the remote work under the constraint that a single mistake meant a lockout thousands of kilometres from a keyboard [I for the distance].

## 8. What changed in the public version

Behaviour kept from the original:

- the autoconnect policy
- detaching
- the join, watch and fallback logic
- the guard and its thresholds
- the portal heuristics: the same JavaScript and scoring, and "No" to marketing questions
- screenshots of every portal step
- test mode
- the laptop controller's join/fallback/status

Changes made while generalizing:

- **Configuration** instead of hard-coded values. The phone profile name, interface, user, home paths and the Tailscale IP are now `/etc/headless-anywhere/config` and `remote.conf`. The Wi-Fi interface is auto-detected.
- **No password file on the laptop.** `wifi-remote` uses your SSH configuration and keys; sudo prompts through `ssh -t`, or an optional sudoers rule allows `wifi-join` alone.
- **`autoconnect-retries 0`** on the fallback is enforced, as set by hand on Day 1.
- **`--psk` updates an existing profile**, and **`--psk -`** prompts without echo. The profile is created before detaching, so the password never reaches the unit's command line or the journal.
- **Portal details travel privately.** Name, e-mail, room and code go through a root-only request file and the browser's environment, instead of command lines. In the original, `systemctl status wifi-join` showed them.
- **Shutdown awareness:** no switch attempts while the system is stopping.
- **`--check`** (a read-only health check) and **`--enforce`**.
- **Browser choice** (`chrome`, `bundled` or a path) and a user agent with the real browser version instead of a fixed string.
- **Hidden zero-size checkboxes** are ticked with a DOM click when Playwright can't click them.
- **Installer and uninstaller**, example files, and tests: mocks for `nmcli`, `systemctl`, `curl` and `ssh`, a fake portal, and unit tests for the heuristics.
- `--phone` became `--fallback` (`--phone` still works); `evo-wifi` became `wifi-remote`.

Changes after the first technical review of this repository. The review found real gaps, mostly where the generalized version promised more safety than the code enforced:

- **One fallback preflight** for `--check`, the installer and every join: a unique Wi-Fi profile, on a Wi-Fi interface NetworkManager manages, not bound to another interface, not restricted to a user, password stored system-wide. Before, `--check` flagged a hotspot that could not connect at boot, but a join went ahead anyway. The installer now stops with `NOT READY` instead of printing "Installed" after a failed check, and saves which profiles autoconnected before it changed them.
- **No switch without a working safety net.** Every autoconnect write is checked, and a join refuses to leave if any fails. (A failed write inside a pipeline could be hidden by a later success.) The guard must start, with the same configuration as the join, or the join refuses.
- **Bounded recovery.** Each activation waits at most 30 s (`nmcli --wait`; the default can be 90 s). If the hotspot can't be brought up, the failed target is taken down, because NetworkManager doesn't autoconnect a device that is busy with another connection. The join unit has a 4-minute stop deadline for its cleanup. The README's timing table now gives the limits in the code and says they are not measurements.
- **Management access is checked separately from internet access.** A join can be provisional (`--confirm-within`): it stays only if someone runs `sudo wifi-join --confirm RUN` over SSH in time. `wifi-remote join` uses this by default, polls with authenticated batch-mode SSH (honouring `ProxyJump`) on an elapsed-time deadline, and reports the outcome of the run it started. Before, it waited for a TCP port and showed whatever `--status` said, which could be a previous run.
- **One connectivity check.** The portal script used Python's `urllib`, which followed redirects and was not bound to the Wi-Fi interface; it now runs the same `curl` check as `wifi-join`.
- **Root and the portal user no longer share files.** Root's logs are in `/var/log/headless-anywhere` (root only), state in `/run/headless-anywhere`. The portal user creates its own screenshot folders; root never creates, opens or reads files in that user's home. Before, root created the run folder and opened `join.log` under a path whose parents the portal user owned.
- **Chromium's sandbox is on** (Playwright turns it off by default), `--check` starts the browser to prove it works, and the README recommends a dedicated portal user without SSH keys.
- **One switch at a time.** A lock serializes switching commands (the guard skips a round while it is held), request files are per run, runs have names, and `--result RUN` tells what happened to one. Profiles are handled by UUID, and a profile named like the requested SSID is used only if it is for that SSID.
- **Consent is predictable.** Pre-ticked marketing opt-ins are unticked. A marketing "Yes" is never clicked by default: the login stops instead (exit 3) and the machine falls back. With `--allow-marketing`, "Yes" comes only after "No" was clicked twice. Before, a high-scoring "Yes" in another frame could be picked first, and the original answered "Yes" by itself after two failed "No"s.
- **`wifi-remote deploy` was removed.** It replaced two files separately; updating is now `install.sh` again, which refuses while a join runs and replaces files by atomic renames.
- **Setup documentation:** a step-by-step quick start with a check per step (NetworkManager and netplan, a system-wide hotspot profile, SSH keys, the VPN, install, the browser, a reboot test, a test join with SSH on the target, then the laptop helper). Executable scripts, a config parser that tolerates comments, and no placeholder `git clone`.

Changes after the second review, which found that the provisional path still depended on the join worker staying alive:

- **Deadlines are records, not just timers in the worker.** Each run's target UUID, requested minutes and deadlines go to a root-only file before "online" is published. The guard reads it: a run past its confirmation or test deadline goes back to the hotspot even if the network has internet, and if the worker dies before the run is settled, the guard records a result and goes back. A provisional run is decided once, `kept` or `expired`, by creating a symlink (`ln -s` is atomic), so `--confirm`, the worker and the guard can't both win.
- **`--confirm` checks what it confirms:** the current run, its worker alive, online and not yet decided, before the deadline, with the Wi-Fi on that run's network. A stale "online" from a dead run, or a confirmation sent from the hotspot, is refused.
- **Durations are decimal and bounded.** `--test 08` used to pass the digit check and then fail as octal in Bash arithmetic, leaving the machine in the watch loop instead of returning. Minutes are now read with `10#`, range-checked (`--test` 1–1440, `--confirm-within` 1–120; `WAIT_MIN` 0–240, `CONFIRM_MIN` 1–120 on the laptop), and normalized before anything changes.
- **A saved password, not just a flag.** `psk-flags=0` says where a secret should live, not that it exists. As root, the preflight now asks NetworkManager for the hotspot's secret (`nmcli -s`) and only checks that it is not empty; it is never printed. Without sudo, `--check` says this was not checked.
- **Partial failures are visible.** The policy reads its profile list first and fails if that read fails (it used to be a process substitution whose failure was lost). `--fallback` exits 5 when it reached the hotspot but couldn't restore the policy; the guard logs it. `--enforce --dry-run` lists what the policy would change.
- **The installer has one set of settings.** It merges the options given into the existing config (or the example) first, prints the result, and uses it for every check, the files, the health check and the policy. The preview and the saved list of previously autoconnecting profiles come from `wifi-join --enforce --dry-run`, and the installer checks afterwards that nothing is left to change.
- **Consent claims match the checks.** Before each submission the portal script re-reads the page; if a recognized opt-in is still ticked, it stops instead of submitting. A failed field is logged by its description, never its value. The README calls the recognition heuristic and says that values typed as options are visible in that command line while it runs.
- **Quick start:** activating the hotspot from the console, finding the address, installing the SSH server, an open network or `--psk -` for the test join, a disposable profile for the wrong-password test, run names in a quoted shell variable, an honest description of `netplan try`, and the advice to unplug Ethernet when testing management over Wi-Fi. The requirements are stated briefly at the top, and the opening no longer promises that a lockout is impossible.
- The join tests use a fake `tailscale`, so they never talk to the host's daemon.

Changes after the third review, which found two ways a run could still escape the guard, and reproduced both with the mocks:

- **A setup deadline, recorded before the worker can switch.** Until a run reported `online`, it had no deadline: a worker stuck in the portal, or in a Tailscale call without a timeout, left the machine on the target while the guard, seeing an active worker and working internet, did nothing. The command that queues a join now records `SETUP_BY` (10 minutes; joining and the portal take about 6.5 at most) before starting the worker. The guard returns a `joining` run past it, or whose worker died, even if the target has internet. Who wins between the worker reporting `online` and the guard expiring the setup is decided by a symlink, like confirmations. Tailscale is now a bounded diagnostic logged after `online`, not a step on the way to it.
- **A return is complete only when the interface is on the fallback or free.** `to_fallback` took the target down once and ignored the result, and the guard then marked the run ended. If that failed while the hotspot was away, the target stayed active, and NetworkManager never autoconnects a busy device, so the machine stayed on the target for good. Now every failed attempt takes the other profile down and logs a failure. A return that leaves another profile holding the interface keeps the run `returning: ...`, and the guard retries it at every check (each attempt bounded). `--fallback` or a new join also close it.
- **The worker checks the fallback with the full preflight**, just before leaving, and refuses without switching if it fails. It used to check only that the profile existed.
- **One status, written one way.** Every public status goes through one function that writes mode 644 and renames atomically (with umask 077, the file used to be unreadable by the laptop's non-root polling). A repeated `--confirm` checks the network before answering "already confirmed". `--result` exits 4 for `joining` and `returning`, and `wifi-remote` says when a return is still pending.
- **The installer stages before it commits.** The new files and a fresh venv are staged next to the installed version, and the staged `wifi-join` runs the health check and the policy preview with the new settings. A failed check leaves the installed version, its config and the networks untouched. Every replacement is checked, the installed files are compared with the checked ones, and the final line says whether the policy is in place, declined or failed. `tests/test_install.sh` installs into a temporary folder with a fake `python3`.
- **Inputs and platforms.** Durations are bounded in length before arithmetic (a 20-digit value used to wrap around to 1). All scripts run with `LC_ALL=C.UTF-8`, because they parse `nmcli` output that NetworkManager translates; C.UTF-8 rather than C, so that non-ASCII SSIDs are printed as they are. The guard timer asks for 5-second accuracy instead of systemd's default of one minute.
- **Quick start:** apply the policy before the reboot test and check that `--enforce --dry-run` prints nothing; keep a monitor and keyboard before unplugging Ethernet.

**First field test of this repository** (EVO-X3, December 8, 2026, at the author's request, supervised over Tailscale; the [guide](GUIDE.md#field-test-of-this-repository-evo-x3-dec-8-2026) has the details and the version). The installer, the browser check, the portal dry runs and three real joins to a hotel network without a portal worked: a timed confirmed join that went back by itself (the switch took 9 s), an unconfirmed provisional join that went back after its deadline, and a confirmed join that stayed. The phone also stopped broadcasting the hotspot for almost two hours; the machine waited offline and NetworkManager reconnected it by itself when it came back. One finding: NetworkManager's scan list on the machine was stale (only the connected network) until a full scan as root, so the "fallback in range" line is now worded as a hint. The original scripts' `wifi-join` was backed up on the machine before the new one replaced it (same path and unit names).

Changes after the fourth review, which found four more ways to lose a pending return or apply an unaccepted change, with the mocks:

- **A pending return is only handed over to a worker that has started.** A new join used to mark a `returning` run superseded and move the "active" pointer before `systemd-run` had accepted the new worker; if that failed, nobody owned the return. Now the queuing command moves the pointer only after a successful start (it holds the lock until then), and a failed start publishes a result for the new run. The guard retries every `returning` run, not just the active one, unless a join worker is running; that worker takes the pending return over, under the lock, only after its own checks pass, when its exit trap is responsible for going back.
- **Unknown is not free.** `current()` returns an empty string when `nmcli` fails, and that used to look like a disconnected interface, ending the return. A return now ends only when NetworkManager answers with the fallback, or with a disconnected device; a failed query keeps it `returning`. The watch loop also ignores a failed query instead of treating it as "left the network".
- **No markers for the setup deadline.** The worker and the guard used to claim the setup with a symlink before acting; a process stopped right after claiming left a `joining` run that the next guard could no longer expire. The guard now decides from the published state alone: a `joining` run past its deadline is returned, and a check interrupted halfway is simply repeated. The worker records its deadlines before publishing `online`, and refuses to publish after the setup deadline, a minute before the guard acts.
- **The installer can't hand an unaccepted fallback to a running guard.** It now refuses while a return is pending, takes the same lock as the guard, stops the guard timer (only needed during a join), and keeps the installed config when a new `--fallback` is declined.
- The return-time comments said about 2.5 minutes; four attempts can take 200 s (30 s activation, 10 s deactivation and a 10 s pause each).

Changes after the fifth review, which read the field test as support for a supervised preview and found two more ways to keep the guard from finishing a pending return, plus one false success, all with the mocks:

- **The installer checks for a pending return again under its lock.** It checked once at the start, before staging and its prompt. A return that became pending while the operator read the prompt was not seen, and the installer then stopped the guard timer that would have finished it. Now, after taking the lock and before stopping anything, it checks again; if a return is pending, it installs nothing and leaves the guard running.
- **`--psk -` asks for the password before taking the lock.** The guard skips its round while the lock is held, so a password prompt left unanswered kept the machine on the guest network even with the hotspot back. The prompt now comes first; the checks, the policy and the profile change all happen under the lock afterwards, as before.
- **The installer's final policy check counts its own failure.** It looked only at whether `wifi-join --enforce --dry-run` printed something, so a check that failed (NetworkManager not answering) printed nothing and looked like success. It now needs the check to succeed and to list no change. `ensure_default` writes its errors to stderr, so `--dry-run`'s output is only the list of changes.
- **The README's coverage lists follow the field test:** `--test`, provisional joins settled by a live worker, one install and the preflight are no longer listed as untested, and the field tests still to run say which come first.

Still open: **running all of this on real hardware** and measuring recovery times, including the cases the second, third and fourth reviews added ([guide: field tests still to run](GUIDE.md#field-tests-still-to-run)). The mocks show the scripts' decisions, not NetworkManager's or systemd's real behaviour. The guard acts only at its own checks, every 2 minutes and not before 6 minutes after the first join, so a deadline can be overrun by that much when the worker is dead or hung; a guard check that is still retrying a return delays the next one.

## 9. Potential future improvements

- **Measured timings** from the field tests, published in the guide in place of the code limits.
- **Second Wi-Fi adapter mode:** keep the hotspot on one radio and the hotel network on another, so switches never drop the control path.
- **Automatic re-join after reboot** of the last good network, guarded by the same fallback logic. This is deliberately not done today, to keep the boot path trivial.
- **Network-specific notes:** remember which options a given SSID needed (room, surname) so a re-join needs none.
- **WPA3-SAE and hidden networks** in profile creation; maybe 802.1X.
- **A metered-network hint:** set `connection.metered` on the fallback, and document how download jobs can pause on it, as the original download script did by hand.
- **Portal heuristics:**
  - select menus (currently skipped)
  - per-language word lists
  - a corpus of saved real portal pages (sanitized) as regression tests
  - an optional "dry analysis" mode that scores a saved HTML page offline
- **Notification** to the phone when a join succeeds or falls back, for example through a push service, since you can't see the log until you reconnect.
- **The guard as an optional enabled service**, for people who want it after reboots too, kept off by default.
- **A guard that also checks management access**, for example a reachability probe to a peer on the VPN, so a join without `--confirm-within` is protected too.
- **Packaging:** a `.deb` or Arch PKGBUILD; checking against a pinned Playwright version.

## 10. Decisions by the author

The author answered the open questions of the first draft. The history answers are in sections 1 and 2, tagged [R].

- Hotel brands and cities stay out of the public story.
- The AI assistant is not named in the public README.
- License: MIT (see LICENSE).
