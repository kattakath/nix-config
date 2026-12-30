"""mailto-gmail.py <mailto-url>: open a Gmail web compose page for a mailto: link.

The URL is untrusted. Only to/cc/bcc/subject/body survive; each address must match a
conservative allowlist, and every field is re-encoded into the compose URL, which is
handed to /usr/bin/open as one argv entry (no shell). Exit 2 on a rejected link.
"""
import re
import subprocess
import sys
from urllib.parse import parse_qs, quote, unquote, urlencode, urlsplit

ADDR = re.compile(r"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@[A-Za-z0-9.-]{1,253}")
MAX = 8000


def addresses(values):
    out = []
    for v in values:
        for a in unquote(v).split(","):
            a = a.strip()
            if not a:
                continue
            if not ADDR.fullmatch(a):
                sys.exit(2)
            out.append(a)
    return out


def main():
    if len(sys.argv) != 2 or len(sys.argv[1]) > MAX:
        sys.exit(2)
    u = urlsplit(sys.argv[1])
    if u.scheme.lower() != "mailto":
        sys.exit(2)
    q = {k.lower(): v for k, v in parse_qs(u.query, keep_blank_values=True).items()}
    fields = {"view": "cm", "fs": "1"}
    for key, src in (("to", [u.path] + q.get("to", [])), ("cc", q.get("cc", [])),
                     ("bcc", q.get("bcc", []))):
        a = addresses(src)
        if a:
            fields[key] = ",".join(a)
    for key, src in (("su", "subject"), ("body", "body")):
        if q.get(src):
            fields[key] = q[src][0]
    url = "https://mail.google.com/mail/?" + urlencode(fields, quote_via=quote)
    subprocess.run(["/usr/bin/open", url], check=True)


main()
