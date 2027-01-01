# `torrent-leak-proof` — ADR-023 § UDP reopen's pktap leak proof, packaged (torrent-ops design
# step 2): count the off-loopback packets a process TREE sends or receives, by PID, with a
# positive control. Usage, verdicts and exit codes are torrent-leak-proof.py's docstring.
# Needs sudo (Apple's /usr/sbin/tcpdump on pktap), so it runs on demand and at spikes, never
# on a schedule.
#
# no community tool owns this (searched nixpkgs for pktap, leak test, per-process capture):
# netsniff-ng is Linux-only and has no per-process metadata; only Apple's tcpdump reads pktap.
# Python stdlib only (ctypes onto /usr/lib/libproc.dylib for the 20 ms process sampler).
{ writers }:
writers.writePython3Bin "torrent-leak-proof" {
  flakeIgnore = [
    "E501"
    "W503"
  ];
} (builtins.readFile ./torrent-leak-proof.py)
