# The CAA set every code-managed zone publishes (kattakath.com via kattakath-dns.nix,
# snoringirl.com via raspberry-tunnel.nix): one list, so the zones cannot drift apart.
# Cloudflare adds the CAs Universal SSL uses (comodoca, digicert, letsencrypt, pki.goog,
# ssl.com) on its own once any CAA record exists, so this list names only the issuers
# that serve the zones' UNPROXIED names: Let's Encrypt (GitHub Pages) and pki.goog
# (Google-hosted). `issuewild` mirrors `issue`. `key` makes a stable resource name.
[
  {
    key = "issue_letsencrypt";
    tag = "issue";
    value = "letsencrypt.org";
  }
  {
    key = "issue_pki_goog";
    tag = "issue";
    value = "pki.goog";
  }
  {
    key = "issuewild_letsencrypt";
    tag = "issuewild";
    value = "letsencrypt.org";
  }
  {
    key = "issuewild_pki_goog";
    tag = "issuewild";
    value = "pki.goog";
  }
  {
    key = "iodef";
    tag = "iodef";
    value = "mailto:dmarc-reports@kattakath.com";
  }
]
