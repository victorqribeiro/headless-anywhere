#!/usr/bin/env python3
"""A small fake captive portal on 127.0.0.1, for testing portal_login.py offline.

Flow: /generate_204 redirects to /welcome until you are logged in, then
answers 204. /welcome has a "Get Online" link to /form, which asks for e-mail,
name and room, has a terms checkbox (the real input is hidden behind a styled
label), a newsletter opt-in that is already ticked, a link that only opens a
policy pop-up, and a marketing Yes/No question whose answers submit the form.
GET /state shows what was submitted.

    python3 tests/fake_portal.py [--port N] [--reject-no | --choices]

--reject-no makes the portal refuse "No" to marketing: portal_login.py must
then stop, or answer "Yes" only with --allow-marketing. --sticky-opt-in makes
the newsletter box tick itself again when unticked: portal_login.py must then
stop without submitting. --choices puts two "which are you?" screens (buttons
with role=radio) before a form with a CPF and a <button role=checkbox> for the
terms, all on one URL. Prints "PORT <n>" when ready. Nothing leaves this
machine.
"""
import argparse
import html
import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STATE = {"logged_in": False, "submissions": []}
REJECT_NO = False
STICKY = False
CHOICES = False

WELCOME = """<!doctype html><html><head><title>Guest Wi-Fi</title></head><body>
<h1>Welcome to Example Guest Wi-Fi</h1>
<p><a href="/terms">Terms of use</a> | <a href="/privacy">Privacy policy</a></p>
<p><a class="btn" href="/form">Get Online</a></p></body></html>"""

FORM = """<!doctype html><html><head><title>Captive Portal</title>
<style>.real{position:absolute;opacity:0;width:0;height:0} .box{display:inline-block;width:14px;height:14px;border:1px solid #333}
#policy{display:none;position:fixed;top:20%;left:20%;background:#fff;border:1px solid #000;padding:1em}</style></head><body>
<h2>Connect</h2>
<form id="f" method="post" action="/login">
  <div><input type="email" name="email" placeholder="email address"></div>
  <div><input name="name" placeholder="name" required></div>
  <div><input type="tel" name="room_number" placeholder="room number"></div>
  <div><input class="real" type="checkbox" id="terms" name="terms" value="1">
       <label for="terms"><span class="box"></span> I accept the terms of use</label></div>
  <div><input type="checkbox" id="news" name="newsletter" value="1" checked><label for="news">Send me the newsletter</label></div>
  <input type="hidden" name="marketing" id="marketing" value="">
</form>
<a href="javascript:void(0)" data-bs-toggle="modal" onclick="document.getElementById('policy').style.display='block'">
  <p>Do you agree with the Marketing &amp; Cookies Policies?</p></a>
<ul><li><a href="javascript:void(0)" class="submit" onclick="go(1)">Yes</a></li>
    <li><a href="javascript:void(0)" class="submit" onclick="go(0)">No</a></li></ul>
<div id="policy">Marketing policy text... <button type="button" onclick="this.parentElement.style.display='none'">Close</button></div>
<p class="err">{error}</p>
<script>function go(v){document.getElementById('marketing').value=v;document.getElementById('f').submit();}</script>
</body></html>"""


CHOICES_PAGE = """<!doctype html><html><head><title>Portal</title></head><body><div id="root"></div><script>
const root = document.getElementById('root'); const picked = [];
const ask = (q, opts, next) => { root.innerHTML = '<h3>' + q + '</h3><div role="radiogroup">' + opts.map(o =>
    '<button type="button" role="radio" aria-checked="false">' + o + '</button>').join('') + '</div>';
  root.querySelectorAll('button').forEach(b => b.onclick = () => { picked.push(b.innerText); next(); }); };
const form = () => { root.innerHTML = `<form method="post" action="/login">
  <div><input name="email" placeholder="Email"></div><div><input name="name" placeholder="Full name"></div>
  <div><input name="cpf" placeholder="CPF"></div><div><input name="room_number" placeholder="Room"></div>
  <div><button type="button" role="checkbox" aria-checked="false" id="t" style="width:20px;height:20px"></button><input
    type="checkbox" aria-hidden="true" tabindex="-1" name="terms" value="1" style="position:absolute;opacity:0">
    <label for="t">I agree to the terms</label></div>
  <input type="hidden" name="picked"><button type="submit">Finish Registration</button></form>`;
  const t = document.getElementById('t'); root.querySelector('[name=picked]').value = picked.join(',');
  t.onclick = () => { const v = t.getAttribute('aria-checked') !== 'true';
    t.setAttribute('aria-checked', v); t.nextElementSibling.checked = v; }; };
ask('Are you Brazilian or foreigner?', ["I'm Brazilian", "I'm a foreigner"],
    () => ask('Select your profile', ['Employee', 'Guest', 'Visitor'], form));
</script></body></html>"""


def form_page(error):
    page = FORM.replace("{error}", error)
    if STICKY:  # the opt-in ticks itself again whenever it is unticked
        page = page.replace('name="newsletter" value="1" checked>',
                            'name="newsletter" value="1" checked onchange="this.checked = true">')
    return page


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body="", ctype="text/html", headers=None):
        data = body.encode()
        self.send_response(code)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        if code != 204:
            self.send_header("Content-Type", ctype + "; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if code != 204:
            self.wfile.write(data)

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path == "/state":
            return self.send(200, json.dumps(STATE), "application/json")
        if STATE["logged_in"]:
            return self.send(204) if path == "/generate_204" else self.send(200, "<p>You are online.</p>")
        if path == "/welcome":
            return self.send(200, CHOICES_PAGE if CHOICES else WELCOME)
        if path == "/form":
            return self.send(200, form_page(""))
        if path in ("/terms", "/privacy"):
            return self.send(200, "<p>Legal text.</p>")
        return self.send(302, headers={"Location": "/welcome"})

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        form = {k: v[0] for k, v in urllib.parse.parse_qs(self.rfile.read(n).decode()).items()}
        STATE["submissions"].append(form)
        missing = [k for k in ("email", "name", "room_number", "terms") + (("cpf",) if CHOICES else ()) if not form.get(k)]
        if missing:
            return self.send(200, form_page(html.escape("Missing: " + ", ".join(missing))))
        if REJECT_NO and form.get("marketing") == "0":
            return self.send(200, form_page("You must accept marketing to use this network."))
        STATE["logged_in"] = True
        return self.send(200, "<h1>You are connected</h1>")


def main():
    global REJECT_NO, STICKY, CHOICES
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--reject-no", action="store_true")
    ap.add_argument("--sticky-opt-in", action="store_true")
    ap.add_argument("--choices", action="store_true")
    a = ap.parse_args()
    REJECT_NO, STICKY, CHOICES = a.reject_no, a.sticky_opt_in, a.choices
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print(f"PORT {srv.server_address[1]}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
