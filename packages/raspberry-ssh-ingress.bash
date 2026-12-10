# shellcheck shell=bash
# Which interface does THIS SSH session arrive on? Shared by the Pi halves of
# raspberry-wifi-push and cf-tunnel-rotate (each streams its script to the Pi with this
# text in front, so neither needs anything deployed).
#
# $1 is the caller's $SSH_CONNECTION ("client cport server sport"), read BEFORE sudo, whose
# env_reset drops it. The SERVER address names the ingress interface. Prints that interface,
# or nothing when it cannot be placed:
#   lo      the Cloudflare tunnel (cloudflared dials the local sshd)
#   end0    the wired LAN       wlan0  the Wi-Fi LAN
# `ip` is the Pi's own, or a test stub (the callers' RASPBERRY_WIFI_PUSH_ROOT-style seams).
ssh_ingress_iface() {
  local laddr
  laddr=$(awk '{print $3}' <<<"${1:-}")
  laddr="${laddr%%%*}" # an IPv6 link-local carries a %scope suffix
  [ -n "$laddr" ] || return 0
  ip -o addr show | awk -v a="$laddr" '{split($4, p, "/"); if (p[1] == a) {print $2; exit}}'
}
