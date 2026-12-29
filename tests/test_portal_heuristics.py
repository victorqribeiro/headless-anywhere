#!/usr/bin/env python3
"""Unit tests for the captive-portal heuristics in lib/portal_login.py.

No browser and no Playwright needed: the field and button descriptors below
are what DESCRIBE_JS / BUTTONS_JS return. The "email portal" ones are
reconstructed from a real hotel portal (an Aruba gateway redirecting to a
hosted email/name/room form with a marketing Yes/No question) whose first
attempt failed. Run: python3 tests/test_portal_heuristics.py
"""
import argparse
import importlib.util
import os
import pathlib
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("portal_login", HERE.parent / "lib" / "portal_login.py")
pl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pl)


def btn(text, ctx="", tag="a", submit=False, in_form=False, modal=False, cls=""):
    return {"idx": "0", "tag": tag, "submit": submit, "inForm": in_form,
            "modal": modal, "cls": cls, "ctx": ctx, "text": text}


MARKETING_CTX = "do you agree with the marketing & cookies policies? yes no"
EMAIL_PORTAL_BUTTONS = [
    btn("Do you agree with the Marketing & Cookies Policies?", modal=True,
        ctx="please enter your email below ✓ valid please enter your name"),
    btn("Yes", ctx=MARKETING_CTX, cls="submit disable-demo"),
    btn("No", ctx=MARKETING_CTX, cls="submit disable-demo"),
    btn("×", ctx="× marketing policy as a user of this service you must be at"),
    btn("https://privacy.example.com", ctx="collected data may be used by the owner of the"),
    btn("Close", tag="button", ctx="× marketing policy as a user of this service you must be at"),
]


class Buttons(unittest.TestCase):
    def pick(self, btns, skip=()):
        s = pl.score_buttons(btns, skip)
        return s[0][1]["text"] if s else None

    def test_declines_marketing(self):
        self.assertEqual(self.pick(EMAIL_PORTAL_BUTTONS), "No")

    def test_never_clicks_the_question_link(self):
        # The first version clicked this link (it opens a policy pop-up) eight
        # times in a row and never got online.
        texts = [b["text"] for _, b in pl.score_buttons(EMAIL_PORTAL_BUTTONS)]
        self.assertNotIn("Do you agree with the Marketing & Cookies Policies?", texts)

    def test_marketing_yes_never_by_default(self):
        # even with "No" exhausted, Yes to marketing is not a candidate
        scored = pl.score_buttons(EMAIL_PORTAL_BUTTONS, skip={"No"})
        self.assertFalse(any(pl.is_marketing_yes(b) for _, b in scored))

    def test_marketing_yes_only_when_allowed(self):
        # the caller allows it only after --allow-marketing and two "No" clicks
        b = pl.score_buttons(EMAIL_PORTAL_BUTTONS, skip={"No"}, allow_marketing_yes=True)[0][1]
        self.assertEqual(b["text"], "Yes")
        self.assertTrue(pl.is_marketing_yes(b))

    def test_no_preferred_even_when_yes_allowed(self):
        self.assertEqual(pl.score_buttons(EMAIL_PORTAL_BUTTONS, allow_marketing_yes=True)[0][1]["text"], "No")

    def test_plain_yes_is_not_marketing(self):
        b = btn("Yes", ctx="are you a guest of the hotel? yes no")
        self.assertFalse(pl.is_marketing_yes(b))
        self.assertEqual(self.pick([b, btn("No", ctx=b["ctx"])]), "Yes")

    def test_welcome_page(self):
        btns = [btn("PROCEED TO LOGIN", cls="btn"), btn("Terms of use"), btn("Privacy policy")]
        self.assertEqual(self.pick(btns), "PROCEED TO LOGIN")

    def test_avoids_paid_and_social(self):
        btns = [btn("Buy premium access", tag="button"), btn("Continue with Facebook", tag="button"),
                btn("Connect for free", tag="button", in_form=True)]
        self.assertEqual(self.pick(btns), "Connect for free")

    def test_submit_without_text(self):
        btns = [btn("", tag="input", submit=True, in_form=True)]
        self.assertEqual(len(pl.score_buttons(btns)), 1)

    def test_weak_links_ignored(self):
        self.assertIsNone(self.pick([btn("Learn more about our hotel")]))


def answer(text, ctx=""):
    return dict(btn(text, ctx=ctx, tag="button"), radio=True)


class Choices(unittest.TestCase):
    # uAll-hosted hotel portal: two screens of <button role=radio> before the form
    NATIONALITY = [answer("\U0001f1e7\U0001f1f7 I'm Brazilian"), answer("\U0001f30e I'm a foreigner")]

    def test_nationality_only_from_profile(self):
        self.assertEqual(pl.score_buttons(self.NATIONALITY), [])
        s = pl.score_buttons(self.NATIONALITY, choices=["i'm brazilian"])
        self.assertEqual([b["text"] for _, b in s], [self.NATIONALITY[0]["text"]])

    def test_guest_profile(self):
        for t in ("Guest", "H\u00f3spede"):
            s = pl.score_buttons([answer("Employee"), answer("Visitor"), answer(t)])
            self.assertEqual([b["text"] for _, b in s], [t])

    def test_answer_before_submit(self):
        btns = [btn("Connect", tag="button", submit=True, in_form=True), answer("Guest")]
        self.assertEqual(pl.score_buttons(btns)[0][1]["text"], "Guest")

    def test_never_answers_marketing(self):
        self.assertEqual(pl.score_buttons([answer("Yes", ctx=MARKETING_CTX)], choices=["yes"]), [])


def field(hint, type_="text"):
    return {"idx": "0", "type": type_, "checked": False, "value": "", "hint": hint}


PROFILE = {"email": "ann@example.com", "name": "Ann Example", "first_name": "Ann",
           "last_name": "Example", "room": "101", "code": "VOUCHER1", "phone": "555", "zip": "12345"}


class Fields(unittest.TestCase):
    def test_email_portal_fields(self):
        self.assertEqual(pl.value_for(field("email | email | email address | please enter your email below", "email"), PROFILE), "ann@example.com")
        self.assertEqual(pl.value_for(field("name | name | name | please enter your name"), PROFILE), "Ann Example")
        # a tel input that is really the room number
        self.assertEqual(pl.value_for(field("room_number | room_number | room number", "tel"), PROFILE), "101")

    def test_names_and_codes(self):
        self.assertEqual(pl.value_for(field("lastname | surname"), PROFILE), "Example")
        self.assertEqual(pl.value_for(field("firstname | first name"), PROFILE), "Ann")
        self.assertEqual(pl.value_for(field("voucher | access code"), PROFILE), "VOUCHER1")
        self.assertEqual(pl.value_for(field("pwd", "password"), PROFILE), "VOUCHER1")
        self.assertEqual(pl.value_for(field("número da habitación | habitacion"), PROFILE), "101")
        self.assertEqual(pl.value_for(field("mobile number", "tel"), PROFILE), "555")
        self.assertIsNone(pl.value_for(field("favourite colour"), PROFILE))

    def test_cpf(self):
        f = field("cpf | cpf | 000.000.000-00")
        self.assertEqual(pl.value_for(f, {"cpf": "1"}), "1")
        self.assertEqual(pl.unfilled([f], PROFILE), ["cpf | cpf | 000.000.000-00"])

    def test_guest_pass_and_key(self):
        # EconoLodge's self-guest-pass portal: <input id="key" placeholder="guest pass here">
        self.assertEqual(pl.value_for(field("key | guest pass here"), PROFILE), "VOUCHER1")
        self.assertEqual(pl.value_for(field("wifi passkey"), PROFILE), "VOUCHER1")
        self.assertEqual(pl.value_for(field("network key"), PROFILE), "VOUCHER1")
        for h in ("bypass reason", "keyword search", "compass"):
            self.assertIsNone(pl.value_for(field(h), PROFILE), h)

    def test_last_name_falls_back_to_name(self):
        self.assertEqual(pl.value_for(field("surname"), {"name": "Ann Example"}), "Ann Example")


def box(hint, checked=False, idx="0"):
    return {"idx": idx, "type": "checkbox", "checked": checked, "value": "1", "hint": hint}


class Consent(unittest.TestCase):
    def test_terms_ticked(self):
        self.assertEqual(pl.field_actions([box("terms | i accept the terms of use")], PROFILE),
                         [("check", "0", "terms | i accept the terms of use")])

    def test_opt_in_left_unticked(self):
        self.assertEqual(pl.field_actions([box("newsletter | send me the newsletter")], PROFILE), [])

    def test_pre_ticked_opt_in_unticked(self):
        acts = pl.field_actions([box("offers | email me special offers", checked=True),
                                 box("share my details with third-party partners", checked=True, idx="1")], PROFILE)
        self.assertEqual([a[:2] for a in acts], [("uncheck", "0"), ("uncheck", "1")])

    def test_already_ticked_terms_left_alone(self):
        self.assertEqual(pl.field_actions([box("terms", checked=True)], PROFILE), [])

    def test_ticked_opt_ins(self):
        fields = [box("terms", checked=True), box("send me the newsletter", checked=True),
                  box("special offers", checked=False)]
        self.assertEqual(pl.ticked_opt_ins(fields), ["send me the newsletter"])

    def test_stops_when_only_marketing_yes_is_left(self):
        # "No" was refused twice (now skipped), marketing not allowed: stop
        self.assertEqual(pl.choose_button([("frame", EMAIL_PORTAL_BUTTONS)], skip={"No"}), ("stop", None))

    def test_no_first_across_frames(self):
        # a Yes in another frame scoring higher must not win over No
        other = [btn("Yes", ctx=MARKETING_CTX, cls="submit", submit=True, in_form=True)]
        fr, b = pl.choose_button([("f1", other), ("f2", EMAIL_PORTAL_BUTTONS)], allow_marketing_yes=False)
        self.assertEqual((fr, b["text"]), ("f2", "No"))

    def test_marketing_no_is_counted(self):
        self.assertTrue(pl.is_marketing_no(btn("No", ctx=MARKETING_CTX)))
        self.assertFalse(pl.is_marketing_no(btn("No", ctx="are you a guest? yes no")))


class Profile(unittest.TestCase):
    def setUp(self):
        self.saved = {k: os.environ.pop(k) for k in list(os.environ) if k.startswith("HA_")}
        fd, self.path = tempfile.mkstemp(suffix=".json")
        os.write(fd, b'{"email": "file@example.com", "name": "File Name", "first_name": "File"}')
        os.close(fd)

    def tearDown(self):
        os.unlink(self.path)
        for k in list(os.environ):
            if k.startswith("HA_"):
                del os.environ[k]
        os.environ.update(self.saved)

    def args(self, **kw):
        base = dict(room=None, code=None, name=None, last_name=None, email=None)
        base.update(kw)
        return argparse.Namespace(**base)

    def test_file_only(self):
        p = pl.load_profile(self.path, self.args())
        self.assertEqual((p["email"], p["first_name"]), ("file@example.com", "File"))

    def test_environment_overrides_file(self):
        os.environ.update(HA_EMAIL="env@example.com", HA_ROOM="7", HA_NAME="Env Person", HA_CODE="")
        p = pl.load_profile(self.path, self.args())
        self.assertEqual((p["email"], p["room"], p["name"], p["first_name"]),
                         ("env@example.com", "7", "Env Person", "Env"))
        self.assertNotIn("code", p)  # empty values do not override

    def test_command_line_overrides_environment(self):
        os.environ["HA_EMAIL"] = "env@example.com"
        p = pl.load_profile(self.path, self.args(email="cli@example.com"))
        self.assertEqual(p["email"], "cli@example.com")

    def test_missing_file(self):
        p = pl.load_profile("/nonexistent/portal.json", self.args(room="9"))
        self.assertEqual(p, {"room": "9"})


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    unittest.main(verbosity=1)
