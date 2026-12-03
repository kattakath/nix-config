"""Render raspberry's wpa_supplicant.conf from NUL-delimited records on stdin.

usage: raspberry-wifi-conf --country CC < records

Each network is five NUL-terminated fields, in order:
    ssid, passphrase, security, band, role
Secrets travel on stdin, never argv. The whole conf is built and every block
validated BEFORE a byte reaches stdout, so a bad block cannot leave a half
file: wpa_supplicant 2.12 frees the WHOLE config when one block fails to
parse (config_file.c wpa_config_read: `if (errors) ... config = NULL`), and
the Pi then loses every network, not just the bad one.

Exit 0 = conf printed; 1 = usage; 6 = an input failed validation (the
message names the network's 1-based index and the field, never a secret;
a bad country is 6 too).

Every encoding rule below is the pinned wpa_supplicant 2.12 parser's, read in
its source (cited per rule) and exercised against the real binary by
checks.<system>.raspberry-wifi-conf.
"""

import hashlib
import re
import sys

# security -> the blocks one roster entry becomes. `transition` is the
# nixpkgs networking.wireless `fallbackToWPA2` shape (pinned
# nixos/modules/services/networking/wpa_supplicant.nix, increaseWPA3Priority +
# mkWPA2Fallback): an SAE block ranked above a WPA2-only block for the same
# SSID, for cards that cannot finish SAE on a mixed AP.
SECURITY = {
    "": ("wpa2",),
    "wpa2": ("wpa2",),
    "wpa3": ("sae",),
    "transition": ("sae", "wpa2"),
}

# freq_list per band, in MHz (channel centre frequencies). 2.4 GHz depends on
# the country: channels 12-13 are not usable in the FCC/ISED domains
# (US, CA), so those get 1-11 and every other country 1-13 (channel 14 is
# 802.11b-only in JP and left out). 5 GHz lists every 20 MHz UNII-1/2/2e/3
# centre; the kernel's regulatory database for `country=` still disables any a
# given country forbids, so a listed frequency is permission to SCAN, not to
# transmit. Kept as a table, not a regdb parse: the point is "this band only".
CH1_11_COUNTRIES = {"US", "CA"}
FREQ_5 = (
    list(range(5180, 5321, 20))
    + list(range(5500, 5721, 20))
    + list(range(5745, 5826, 20))
)


def freq_list(band, country):
    if band in ("", "any"):
        return None
    if band == "2.4":
        top = 11 if country in CH1_11_COUNTRIES else 13
        return [2407 + 5 * ch for ch in range(1, top + 1)]
    if band == "5":
        return FREQ_5
    raise ValueError("band must be any, 2.4 or 5")


def has_ctrl(b):
    # common.c has_ctrl_char: a byte below 32, or 127. The parser rejects a
    # quoted passphrase holding one ("Invalid passphrase character").
    return any(c < 32 or c == 127 for c in b)


def quotable(b):
    # Plain quoted form: the parser takes the bytes up to the LAST `"` and
    # decodes NO escapes (common.c wpa_config_parse_string; config.c
    # wpa_config_parse_psk, the same os_strrchr rule), so a backslash is
    # written as itself. A `"` is unsafe: utils/config.c wpa_config_get_line
    # strips `#` comments by PAIRING quotes, so an embedded `"` followed by
    # `#` truncates the line. Printable ASCII without `"` is always safe.
    return all(32 <= c <= 126 for c in b) and b'"' not in b


def shown(b):
    # For a `#` comment line: never let a byte start a new config line.
    s = b.decode("utf-8", errors="backslashreplace")
    return "".join(
        ch if 32 <= ord(ch) != 127 else "\\x%02x" % ord(ch) for ch in s
    )


def fail(idx, field, why):
    sys.stderr.write(
        "raspberry-wifi-conf: network %d: %s %s; "
        "nothing written.\n" % (idx, field, why)
    )
    sys.exit(6)


def render(country, nets):
    out = [
        "country=%s" % country,
        "ctrl_interface=/run/wpa_supplicant",
        "update_config=1",
    ]
    blocks = []
    for idx, (ssid, pw, sec, band, role) in enumerate(nets, 1):
        if not 1 <= len(ssid) <= 32:
            fail(idx, "ssid", "must be 1-32 bytes (got %d)" % len(ssid))
        try:
            kinds = SECURITY[sec.decode("ascii", "replace")]
        except KeyError:
            fail(idx, "security", "must be wpa2, wpa3 or transition")
        try:
            freqs = freq_list(band.decode("ascii", "replace"), country)
        except ValueError as e:
            fail(idx, "band", str(e))
        # IEEE 802.11 / wpa_passphrase: 8..63 bytes; config.c
        # wpa_config_parse_psk enforces the same range on a quoted value.
        if not 8 <= len(pw) <= 63:
            fail(idx, "passphrase", "must be 8-63 bytes (got %d)" % len(pw))
        if has_ctrl(pw):
            fail(idx, "passphrase", "holds a control character")
        if has_ctrl(role):
            fail(idx, "role", "holds a control character")
        for kind in kinds:
            blocks.append((kind, ssid, pw, freqs, role))

    n = len(blocks)
    for j, (kind, ssid, pw, freqs, role) in enumerate(blocks):
        lines = ["network={"]
        if role:
            lines.append("    # role: %s" % shown(role))
        if quotable(ssid):
            lines.append('    ssid="%s"' % ssid.decode("ascii"))
        else:
            # The SSID is not a secret; a readable copy stops the wrong
            # network being planted twice. Unquoted hex = raw bytes
            # (wpa_config_parse_string's hex branch).
            lines.append("    # ssid (decoded): %s" % shown(ssid))
            lines.append("    ssid=%s" % ssid.hex())
        if kind == "sae":
            # SAE needs the password itself; an SSID-bound PMK is useless
            # to it. sae_password goes through wpa_config_parse_string, so
            # unquoted hex is its raw bytes. ieee80211w=2: SAE requires PMF.
            lines.append("    key_mgmt=SAE")
            lines.append("    ieee80211w=2")
            if quotable(pw):
                lines.append('    sae_password="%s"' % pw.decode("ascii"))
            else:
                lines.append("    sae_password=%s" % pw.hex())
        else:
            lines.append("    key_mgmt=WPA-PSK")
            if quotable(pw):
                lines.append('    psk="%s"' % pw.decode("ascii"))
            else:
                # The upstream-documented forms are an ASCII passphrase or
                # 64 hex digits of the raw PSK (wpa_supplicant.conf `psk`).
                # An unquoted psk is ONLY ever that PMK (wpa_config_parse_psk:
                # hexstr2bin(value, ssid->psk, PMK_LEN)), so a hex-dumped
                # passphrase fails the block. Compute the PMK as
                # wpa_passphrase does: PBKDF2-HMAC-SHA1(pw, ssid, 4096, 32).
                pmk = hashlib.pbkdf2_hmac("sha1", pw, ssid, 4096, 32)
                lines.append("    psk=%s" % pmk.hex())
        if freqs:
            lines.append("    freq_list=%s" % " ".join(map(str, freqs)))
        # Rank over the EXPANDED block list, so a transition entry's two
        # blocks sit strictly between its neighbours. One block, no rank.
        if n > 1:
            lines.append("    priority=%d" % (n - j))
        lines.append("}")
        out.extend(lines)
    return "\n".join(out) + "\n"


def main(argv):
    if len(argv) == 2 and argv[1] in ("-h", "--help"):
        print(__doc__.strip().splitlines()[2])
        return 0
    if len(argv) != 3 or argv[1] != "--country":
        sys.stderr.write("usage: raspberry-wifi-conf --country CC < records\n")
        return 1
    country = argv[2].upper()
    if not re.fullmatch(r"[A-Z]{2}", country):
        # 6, not 1: usually the roster's `country`, i.e. bad conf input.
        sys.stderr.write(
            "raspberry-wifi-conf: country must be 2 letters; "
            "nothing written.\n"
        )
        return 6
    data = sys.stdin.buffer.read()
    fields = data.split(b"\0")
    if fields[-1] != b"" or (len(fields) - 1) % 5 or len(fields) == 1:
        sys.stderr.write(
            "raspberry-wifi-conf: stdin must be 5 NUL-terminated fields "
            "per network, at least one network\n"
        )
        return 1
    fields = fields[:-1]
    nets = [tuple(fields[i:i + 5]) for i in range(0, len(fields), 5)]
    sys.stdout.write(render(country, nets))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
