#!/usr/bin/env python3
"""Log in to a Wi-Fi captive portal with a headless Chromium-based browser.

Fills the fields it recognises (email, name, first/last name, room, access
code, phone, postcode) from the portal profile plus per-run values, ticks
terms checkboxes, unticks marketing opt-ins, clicks the most likely "connect"
button, and repeats over a few pages until the connectivity check answers 204.
It never agrees to marketing unless allowed (HA_ALLOW_MARKETING=1 or
--allow-marketing), and then only after "No" was tried twice. Each step's
screenshot, HTML and URL go to --out. Exit status 0 means online.

wifi-join runs this as an unprivileged user and passes per-run values in the
environment (HA_ROOM, HA_CODE, HA_NAME, HA_LAST_NAME, HA_EMAIL), the check URL
and Wi-Fi interface (HA_CHECK_URL, HA_IFACE), the browser (HA_BROWSER:
"chrome", "bundled" or an absolute path) and HA_SANDBOX ("yes"/"no"). The
command-line options do the same for manual runs and take precedence.
--smoke only starts the browser and prints its version.
"""
import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import time

CHECK = os.environ.get("HA_CHECK_URL") or "http://connectivitycheck.gstatic.com/generate_204"
IFACE = os.environ.get("HA_IFACE") or ""
# A plain-HTTP page that never redirects to HTTPS, so the portal can intercept it.
START = "http://neverssl.com/"
# Headless Chrome announces itself as "HeadlessChrome"; send an ordinary
# desktop user agent instead. The version is filled in from the real browser.
UA_TEMPLATE = ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
               "(KHTML, like Gecko) Chrome/{} Safari/537.36")

GOOD_BTN = re.compile(
    r"connect|accept|agree|continue|submit|log ?in|sign ?in|get online|go online|"
    r"start|free|complimentary|proceed|next|confirm|join|access|register|"
    r"enter|^ok$|^go$|i understand", re.I)
BAD_BTN = re.compile(
    r"cancel|decline|disagree|back|terms|privacy|policy|premium|purchase|buy|"
    r"pay|upgrade|credit|card|facebook|google|apple|linkedin|twitter|"
    r"language|english|español|help|forgot", re.I)
OPT_OUT = re.compile(r"newsletter|marketing|promo|offers|subscribe|news|updates|partners|"
                     r"third[- ]part|advertis", re.I)
YES = re.compile(r"yes|sim|s[ií]|oui|ja", re.I)
NO = re.compile(r"no|n[aã]o|non|nein|no,? thanks?", re.I)
# "Select your profile" screens: the answer of someone staying at the hotel.
GUEST = re.compile(r"\bguest\b|\bh[oó]spede\b|\bhu[eé]sped\b", re.I)

# Describes every visible form control in a frame, with a "hint" string made
# of its attributes and label text.
DESCRIBE_JS = r"""
() => {
  const vis = e => { const r = e.getBoundingClientRect(); const s = getComputedStyle(e);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const out = [];
  document.querySelectorAll('input, textarea, select, button[role=checkbox]').forEach((e, i) => {
    // a styled <button role=checkbox> (Radix and similar) works like a checkbox
    const custom = e.tagName === 'BUTTON';
    const t = custom ? 'checkbox' : (e.type || e.tagName).toLowerCase();
    // ...and the hidden native input that mirrors it is not a control
    const prev = e.previousElementSibling;
    if (!custom && e.getAttribute('aria-hidden') === 'true' && prev &&
        ['checkbox', 'radio'].includes(prev.getAttribute('role'))) return;
    if (['hidden', 'submit', 'button', 'image', 'reset', 'file'].includes(t)) return;
    // custom checkboxes often hide the real input; accept those if a label is visible
    const lab = [...(e.labels || [])].map(l => l.innerText).join(' ');
    const labVis = [...(e.labels || [])].some(vis);
    if (!vis(e) && !((t === 'checkbox' || t === 'radio') && labVis)) return;
    e.setAttribute('data-wp-idx', String(i));
    const near = (e.closest('label, div, p, li, td') || {}).innerText || '';
    out.push({idx: String(i), type: t,
      checked: custom ? e.getAttribute('aria-checked') === 'true' : !!e.checked, value: e.value || '',
      hint: [e.name, e.id, e.placeholder, e.getAttribute('aria-label'),
             e.getAttribute('autocomplete'), e.title, lab, near.slice(0, 160)]
             .filter(Boolean).join(' | ').toLowerCase()});
  });
  return out;
}
"""

# Is this checkbox (native, or a <button role=checkbox>) ticked?
CHECKED_JS = "e => e.tagName === 'INPUT' ? e.checked : e.getAttribute('aria-checked') === 'true'"

BUTTONS_JS = r"""
() => {
  const vis = e => { const r = e.getBoundingClientRect(); const s = getComputedStyle(e);
    return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const out = [];
  document.querySelectorAll('button, input[type=submit], input[type=button], input[type=image], a, [role=button], [role=radio]')
    .forEach((e, i) => {
      if (!vis(e) || e.disabled || e.getAttribute('role') === 'checkbox') return;
      const radio = e.getAttribute('role') === 'radio';
      if (radio && (e.tagName === 'INPUT' || e.getAttribute('aria-checked') === 'true')) return;
      e.setAttribute('data-wp-btn', String(i));
      // text of the nearest block holding more than the button: tells what a Yes/No answers
      const own = (e.innerText || '').length;
      let c = e;
      for (let k = 0; k < 6 && c.parentElement; k++) {
        c = c.parentElement; if ((c.innerText || '').length > own + 30) break; }
      out.push({idx: String(i), tag: e.tagName.toLowerCase(), radio,
        submit: e.type === 'submit' || e.type === 'image', inForm: !!e.closest('form'),
        modal: !!(e.getAttribute('data-bs-toggle') || e.getAttribute('data-toggle')),
        cls: (e.className && e.className.baseVal === undefined ? e.className : '').toLowerCase(),
        ctx: (c.innerText || '').replace(/\s+/g, ' ').slice(0, 300).toLowerCase(),
        text: (e.innerText || e.value || e.getAttribute('aria-label') || e.title || e.alt || '')
              .replace(/\s+/g, ' ').trim().slice(0, 80)});
    });
  return out;
}
"""


def online():
    """The same check as wifi-join: HTTP 204 over the Wi-Fi interface, no redirects."""
    cmd = ["curl", "-s", "-m", "8", "-o", "/dev/null", "-w", "%{http_code}"]
    if IFACE:
        cmd += ["--interface", IFACE]
    try:
        r = subprocess.run(cmd + [CHECK], capture_output=True, text=True, timeout=12)
        return r.stdout.strip() == "204"
    except (OSError, subprocess.SubprocessError):
        return False


def wait_online(seconds):
    end = time.time() + seconds
    while time.time() < end:
        if online():
            return True
        time.sleep(2)
    return False


def value_for(field, prof):
    """Pick the profile value for a text-like field, or None."""
    h, t = field["hint"], field["type"]
    if t == "email" or re.search(r"e-?mail", h):
        return prof.get("email")
    if re.search(r"\bcpf\b", h):
        return prof.get("cpf")
    if re.search(r"room|habitaci|quarto|zimmer|chambre", h):
        return prof.get("room")
    if re.search(r"last|surname|family|apellido|sobrenome|nachname", h):
        return prof.get("last_name") or prof.get("name")
    if re.search(r"first|given|nombre|prenom|vorname", h):
        return prof.get("first_name") or prof.get("name")
    # "guest pass", "Wi-Fi key", "passkey": EconoLodge's box is id=key, "guest pass here"
    if re.search(r"access.?code|voucher|passcode|pass.?key|\bpass\b|\bkey\b|pin\b|code|password|senha",
                 h) or t == "password":
        return prof.get("code")
    if re.search(r"zip|postal|cep\b", h):
        return prof.get("zip")
    if t == "tel" or re.search(r"phone|mobile|tel[eé]fono|celular", h):
        return prof.get("phone")
    if re.search(r"name|nome", h):
        return prof.get("name")
    return None


def unfilled(fields, prof):
    """Hints of empty text fields the profile has no value for (for the log)."""
    return [f["hint"][:60] for f in fields
            if f["type"] not in ("checkbox", "radio") and not f["type"].startswith("select")
            and not f["value"] and not value_for(f, prof)]


def field_actions(fields, prof):
    """Decide what to do with the form controls of one frame (from DESCRIBE_JS).

    Returns [(action, idx, detail)]: action is "fill" (detail = value), "check",
    "uncheck" (a pre-ticked marketing opt-in) or "radio" (detail = hint).
    Terms-like checkboxes are ticked; marketing opt-ins are never ticked.
    """
    acts, radios_done = [], set()
    for f in fields:
        t, h = f["type"], f["hint"]
        if t == "checkbox":
            if OPT_OUT.search(h):
                if f["checked"]:
                    acts.append(("uncheck", f["idx"], h[:60]))
            elif not f["checked"]:
                acts.append(("check", f["idx"], h[:60]))
        elif t == "radio":
            if not f["checked"] and h not in radios_done and \
                    re.search(r"free|complimentary|basic|standard|gratis|grátis", h):
                radios_done.add(h)
                acts.append(("radio", f["idx"], h[:60]))
        elif not t.startswith("select"):
            v = value_for(f, prof)
            if v and f["value"] != v:
                acts.append(("fill", f["idx"], str(v)))
    return acts


def ticked_opt_ins(fields):
    """Hints of recognized marketing opt-in checkboxes that are ticked."""
    return [f["hint"][:60] for f in fields
            if f["type"] == "checkbox" and f["checked"] and OPT_OUT.search(f["hint"])]


def frame_fields(frame):
    try:
        return frame.evaluate(DESCRIBE_JS)
    except Exception:
        return []


def fill_frame(frame, prof, log):
    try:
        fields = frame.evaluate(DESCRIBE_JS)
    except Exception:
        return []
    done = []
    hints = {f["idx"]: f["hint"][:60] for f in fields}
    for h in unfilled(fields, prof):
        log(f"   no value for field {h!r}")
    for action, idx, detail in field_actions(fields, prof):
        loc = frame.locator(f'[data-wp-idx="{idx}"]')
        try:
            if action == "fill":
                loc.fill(detail, timeout=3000)
                done.append(("fill", hints[idx]))
                continue
            want = action != "uncheck"
            try:
                (loc.check if want else loc.uncheck)(timeout=2000)
            except Exception:
                try:
                    (loc.check if want else loc.uncheck)(timeout=2000, force=True)
                except Exception:
                    # a zero-size input behind a styled label cannot be clicked
                    # by coordinates; a DOM click still toggles it
                    loc.evaluate("(e, want) => { if ((" + CHECKED_JS + ")(e) !== want) e.click(); }", want)
            if loc.evaluate(CHECKED_JS) != want:   # report what happened, not what was tried
                raise RuntimeError("the box did not change")
            done.append((action, hints[idx]))
        except Exception as e:   # the field's description, never the value typed
            log(f"   could not {action} field {hints[idx]!r}: {e.__class__.__name__}")
    return done


def choice_wanted(b, choices=()):
    """Is this answer of a "which are you?" screen one to pick?

    choices: texts from the profile's "choices", matched as whole words, any
    case. Without a match only "Guest" is picked: anything else (nationality,
    say) is not guessed.
    """
    return bool(GUEST.search(b["text"]) or any(
        re.search(r"(?<!\w)" + re.escape(c) + r"(?!\w)", b["text"], re.I) for c in choices if c))


def score_buttons(btns, skip=(), allow_marketing_yes=False, choices=()):
    """Score button descriptors (from BUTTONS_JS); return [(score, button)], best first.

    A "Yes" to a marketing question is never a candidate unless
    allow_marketing_yes is true (the caller allows it only after "No" failed).
    """
    scored = []
    for b in btns:
        t = b["text"]
        if not t and not b["submit"]:
            continue
        if t in skip:
            continue
        # links that only open a policy pop-up, or a question rather than an answer
        if b["modal"] or t.endswith("?"):
            continue
        if t and BAD_BTN.search(t) and not re.search(r"connect|get online|go online", t, re.I):
            continue
        if b.get("radio"):                    # an answer, not a button: before any submit
            if choice_wanted(b, choices) and not OPT_OUT.search(b["ctx"]):
                scored.append((30, b))
            continue
        s = 0
        marketing_q = bool(OPT_OUT.search(b["ctx"]))
        if YES.fullmatch(t):
            if marketing_q and not allow_marketing_yes:
                continue
            s += 7 if marketing_q else 9
        elif NO.fullmatch(t):
            if not marketing_q:
                continue
            s += 12                           # decline marketing, still logs in
        if t and GOOD_BTN.search(t):
            s += 10
        if re.search(r"connect|get online|go online|accept", t, re.I):
            s += 5
        if b["submit"] or re.search(r"\b(submit|btn-primary|login|connect)\b", b["cls"]):
            s += 4
        if b["inForm"]:
            s += 2
        if b["tag"] == "a" and s < 9:
            continue
        if s > 0:
            scored.append((s, b))
    scored.sort(key=lambda x: -x[0])
    return scored


def choose_button(frames_btns, skip=(), allow_marketing_yes=False, choices=()):
    """Pick the button to click among all frames: [(frame, buttons)] -> (frame, button).

    Returns (None, None) when nothing fits, and ("stop", None) when the only way
    on seems to be agreeing to marketing, which is not allowed.
    """
    best = None
    for fr, btns in frames_btns:
        sc = score_buttons(btns, skip, allow_marketing_yes, choices)
        if sc and (best is None or sc[0][0] > best[0]):
            best = (sc[0][0], fr, sc[0][1])
    if best:
        return best[1], best[2]
    if not allow_marketing_yes and any(is_marketing_yes(b) for _, btns in frames_btns for b in btns):
        return "stop", None
    return None, None


def is_marketing_no(b):
    return bool(NO.fullmatch(b["text"]) and OPT_OUT.search(b["ctx"]))


def frame_buttons(frame):
    try:
        return frame.evaluate(BUTTONS_JS)
    except Exception:
        return []


def is_marketing_yes(b):
    return bool(YES.fullmatch(b["text"]) and OPT_OUT.search(b["ctx"]))


def load_profile(path, args):
    prof = {}
    p = pathlib.Path(path)
    if p.exists():
        prof = json.loads(p.read_text())
    env = {"room": "HA_ROOM", "code": "HA_CODE", "name": "HA_NAME",
           "last_name": "HA_LAST_NAME", "email": "HA_EMAIL"}
    for k, var in env.items():
        v = getattr(args, k, None) or os.environ.get(var)
        if v:
            prof[k] = v
    if (getattr(args, "name", None) or os.environ.get("HA_NAME")) and prof.get("name"):
        prof["first_name"] = prof["name"].split()[0]
    return prof


def launch(pw, headed):
    choice = os.environ.get("HA_BROWSER") or "chrome"
    sandbox = (os.environ.get("HA_SANDBOX") or "yes") != "no"
    # Portals intercept plain HTTP, so the start page must load over HTTP.
    # HttpsUpgrades: no automatic HTTPS upgrade. HttpsFirstBalancedMode*: Chrome
    # 159 turns on HTTPS-First "balanced" mode by default, and with upgrades off
    # it blocks every HTTP page (net::ERR_BLOCKED_BY_CLIENT in headless).
    opts = dict(headless=not headed, chromium_sandbox=sandbox,
                args=["--no-first-run",
                      "--disable-features=HttpsUpgrades,HttpsFirstBalancedMode,"
                      "HttpsFirstBalancedModeAutoEnable"])
    if choice == "chrome":
        opts["channel"] = "chrome"
    elif choice.startswith("/"):
        opts["executable_path"] = choice
    elif choice != "bundled":
        raise SystemExit(f"HA_BROWSER must be 'chrome', 'bundled' or an absolute path, not {choice!r}")
    return pw.chromium.launch(**opts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--profile",
                    default=str(pathlib.Path.home() / ".config/headless-anywhere/portal.json"))
    ap.add_argument("--out", default="/tmp/headless-anywhere-portal")
    ap.add_argument("--room")
    ap.add_argument("--code", help="access code / voucher / portal password")
    ap.add_argument("--name", help="full name; the first word also fills first-name fields")
    ap.add_argument("--last-name", dest="last_name")
    ap.add_argument("--email")
    ap.add_argument("--url", default=START, help="page to open first")
    ap.add_argument("--steps", type=int, default=8)
    ap.add_argument("--headed", action="store_true", help="show the window (needs a display)")
    ap.add_argument("--allow-marketing", action="store_true",
                    help="agree to marketing if the portal refuses \"No\" twice")
    ap.add_argument("--smoke", action="store_true", help="only start the browser and print its version")
    a = ap.parse_args()
    allow_mkt = a.allow_marketing or os.environ.get("HA_ALLOW_MARKETING") == "1"

    if a.smoke:
        try:
            from playwright.sync_api import sync_playwright
            with sync_playwright() as pw:
                b = launch(pw, False)
                print(f"browser {b.version}")
                b.close()
            return 0
        except Exception as e:
            hint = "" if (os.environ.get("HA_SANDBOX") or "yes") == "no" else \
                " (if the error mentions the sandbox, see BROWSER_SANDBOX in the config)"
            print(f"{e.__class__.__name__}: {str(e)[:400]}{hint}", file=sys.stderr)
            return 1

    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True, mode=0o700)
    logf = open(out / "portal.log", "a")

    def log(msg):
        line = time.strftime("%H:%M:%S ") + msg
        print(line, flush=True)
        logf.write(line + "\n")
        logf.flush()

    try:
        prof = load_profile(a.profile, a)
    except (OSError, ValueError) as e:
        log(f"cannot read the portal profile {a.profile}: {e}")
        return 2

    if online():
        log("already online")
        return 0

    try:
        from playwright.sync_api import sync_playwright
    except ImportError:
        log("Playwright is not installed in this Python (run install.sh, or use its venv)")
        return 2

    with sync_playwright() as pw:
        try:
            browser = launch(pw, a.headed)
        except Exception as e:
            log(f"cannot start the browser ({os.environ.get('HA_BROWSER') or 'chrome'}): "
                f"{e.__class__.__name__}: {str(e)[:300]}")
            return 2
        ctx = browser.new_context(user_agent=UA_TEMPLATE.format(browser.version),
                                  ignore_https_errors=True,
                                  viewport={"width": 1280, "height": 900})
        page = ctx.new_page()
        try:
            page.goto(a.url, wait_until="domcontentloaded", timeout=30000)
        except Exception as e:
            log(f"first load: {e.__class__.__name__}: {str(e)[:200]}")
        idle_steps = 0
        tries = {}  # (url, button text) -> clicks, to stop repeating a dead button
        marketing_no = 0  # clicks on "No" to a marketing question
        for step in range(a.steps):
            try:
                page.wait_for_load_state("networkidle", timeout=12000)
            except Exception:
                pass
            time.sleep(1.5)  # meta refreshes, JS redirects
            if len(ctx.pages) > 1:  # portal opened a new tab: follow it
                page = ctx.pages[-1]
            tag = f"step{step:02d}"
            try:
                page.screenshot(path=str(out / f"{tag}.png"), full_page=True)
                (out / f"{tag}.html").write_text(page.content())
            except Exception as e:
                log(f"snapshot failed: {e.__class__.__name__}")
            try:
                title = page.title()[:80]
            except Exception:
                title = "?"
            log(f"{tag} url={page.url} title={title!r}")
            if online():
                log("ONLINE")
                return 0

            try:
                page.keyboard.press("Escape")  # close stray pop-ups (policy text etc.)
            except Exception:
                pass
            acted = []
            for fr in page.frames:
                acted += fill_frame(fr, prof, log)
            for kind, h in acted:
                log(f"   {kind}: {h}")

            clicked = False
            skip = {t for (u, t), n in tries.items() if u == page.url and n >= 2}
            frames_btns = [(fr, frame_buttons(fr)) for fr in page.frames]
            # "Yes" to marketing: only if allowed, and only after "No" failed twice
            # never submit with a recognized marketing opt-in still ticked
            still = [h for f in page.frames for h in ticked_opt_ins(frame_fields(f))]
            if still and not allow_mkt:
                log(f"STOPPED: could not untick a marketing opt-in ({still[0]!r}); not submitting. "
                    "Look at the screenshots; to submit anyway, run wifi-join again with --allow-marketing.")
                browser.close()
                return 3
            if still:
                log(f"   WARNING: a marketing opt-in is still ticked ({still[0]!r}); submitting (allowed)")
            fr, b = choose_button(frames_btns, skip, allow_mkt and marketing_no >= 2,
                                  prof.get("choices") or ())
            if fr == "stop":
                log("STOPPED: the portal seems to require agreeing to marketing, which is not allowed. "
                    "Look at the screenshots; to allow it, run wifi-join again with --allow-marketing.")
                browser.close()
                return 3
            if b:
                key = (page.url, b["text"])
                tries[key] = tries.get(key, 0) + 1
                if is_marketing_no(b):
                    marketing_no += 1
                if is_marketing_yes(b):
                    log("   WARNING: answering Yes to a marketing question (allowed; No did not get online)")
                log(f"   click: {b['tag']} {b['text']!r}")
                try:
                    fr.locator(f'[data-wp-btn="{b["idx"]}"]').click(timeout=5000)
                except Exception:
                    fr.locator(f'[data-wp-btn="{b["idx"]}"]').click(timeout=5000, force=True)
                clicked = True
            answers = [x["text"] for _, bs in frames_btns for x in bs if x["radio"]]
            if answers and not clicked:
                log(f"   no known answer among {answers}; add one to \"choices\" in portal.json")
            if not clicked and acted:
                log("   no button found, pressing Enter")
                page.keyboard.press("Enter")
                clicked = True

            if clicked:
                idle_steps = 0
                if wait_online(15):
                    log("ONLINE")
                    try:
                        page.screenshot(path=str(out / "final.png"), full_page=True)
                    except Exception:
                        pass
                    return 0
            else:
                idle_steps += 1
                log("   nothing to do on this page")
                if idle_steps >= 2:
                    log("   reopening start page")
                    try:
                        page.goto(a.url, wait_until="domcontentloaded", timeout=30000)
                    except Exception:
                        pass
                    idle_steps = 0
        browser.close()
    ok = wait_online(10)
    log("ONLINE" if ok else "FAILED: still offline")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
