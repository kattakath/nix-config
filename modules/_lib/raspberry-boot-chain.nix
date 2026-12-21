# The LIVE Pi's FIRMWARE boot chain, as last reviewed. Shared DATA, read by
# checks.<system>.raspberry-boot-chain (modules/parts/checks.nix).
#
# The weekly flake bump moves nixos-hardware (config.txt rendering, the FIRMWARE
# installer) and nixpkgs (U-Boot, the GPU firmware) unattended. A change here lands on
# the shared FIRMWARE partition at the next deploy and takes effect at the next REBOOT,
# outside magic rollback, so the check fails until a human reviews it and edits this file.
{
  # sha256 of the rendered config.txt (hardware.raspberry-pi.configtxt.file's text).
  configTxt = "72109bc4dc1cc7e37376b7b24628021a770218156597c46aca201ca7cfa09a6f";
  gpuFirmware = "raspberrypi-firmware-1.20260915";
  uboot = "uboot-rpi_arm64_defconfig-2026.10";
  # sha256 of nixos-hardware's raspberry-pi/common/firmware.nix (the installer it runs).
  installer = "c549c24bb0750a3f3d90cbd6bf6217859bb318b64b93b556c537ec4d50d784c8";
}
