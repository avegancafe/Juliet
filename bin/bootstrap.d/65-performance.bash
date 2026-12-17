# shellcheck shell=bash disable=SC2034  # globals are shared across modules
# Sourced by bin/juliet-bootstrap (never run directly).
# performance (Gentoo): a faster boot and quicker builds. Fedora already ships
# zram swap by default, and its packages can't take a newer CPU baseline, so
# these steps are Gentoo-only. No initramfs step: Gentoo's dracut is already
# host-only (hostonly="yes" in /usr/lib/dracut/dracut.conf.d/01-gentoo.conf).
category performance log "⚡ Tuning boot and build performance..." "Tune boot and build performance?" \
  setup-grub-timeout setup-efi-automount \
  setup-binhost-v3 setup-zram setup-portage-tmpfs setup-power-profile

# GRUB's menu waits 5 seconds unless told otherwise, on every boot. One second
# still shows it, so Windows stays a keypress away (arrow keys stop the timer).
GRUB_JULIET_TIMEOUT=1

setup-grub-timeout() {
  local grub=/etc/default/grub cfg=/boot/grub/grub.cfg
  substep "Shortening the GRUB menu timeout to ${GRUB_JULIET_TIMEOUT}s..."
  if [[ ! -f "$grub" ]]; then
    skip "no $grub (not GRUB?)"
    return
  fi

  local set_ok=false cfg_ok=false
  grep -qE "^[[:space:]]*GRUB_TIMEOUT=[\"']?${GRUB_JULIET_TIMEOUT}[\"']?[[:space:]]*$" "$grub" && set_ok=true
  sudo grep -qE "^[[:space:]]*set timeout=${GRUB_JULIET_TIMEOUT}$" "$cfg" 2> /dev/null && cfg_ok=true
  if [[ "$set_ok" == true && "$cfg_ok" == true ]]; then
    unchanged "already ${GRUB_JULIET_TIMEOUT}s"
    return
  fi

  if [[ "$set_ok" != true ]]; then
    sudo cp -n "$grub" "$grub.juliet-orig" &> /dev/null || true
    if grep -qE '^[[:space:]]*#?[[:space:]]*GRUB_TIMEOUT=' "$grub"; then
      sudo sed -i -E "0,/^[[:space:]]*#?[[:space:]]*GRUB_TIMEOUT=.*/s//GRUB_TIMEOUT=${GRUB_JULIET_TIMEOUT}/" "$grub"
    else
      printf 'GRUB_TIMEOUT=%s\n' "$GRUB_JULIET_TIMEOUT" | sudo tee -a "$grub" > /dev/null
    fi || { bootstrap_error "Failed to edit $grub" \
      "Set GRUB_TIMEOUT=${GRUB_JULIET_TIMEOUT} by hand, then: sudo grub-mkconfig -o $cfg"; return; }
  fi
  regenerate-grub-cfg grub-timeout || return
  notice "The GRUB menu waits ${GRUB_JULIET_TIMEOUT}s from the next boot."
}

setup-grub-timeout-applicable() { is-gentoo && [[ -f /etc/default/grub ]]; }

# Mount the EFI partition on first access instead of during boot. Only GRUB's
# own updates write there, and a vfat check-and-mount costs about a second.
# Edits the /efi (or /boot/efi) line of /etc/fstab in place, since its UUID is
# this machine's. Applies from the next boot: remounting it now isn't worth it.
EFI_AUTOMOUNT_OPTS="noauto,x-systemd.automount"

setup-efi-automount() {
  local fstab=/etc/fstab mnt
  substep "Mounting the EFI partition on demand..."
  mnt=$(efi-fstab-mountpoint) || { skip "no /efi or /boot/efi line in $fstab"; return; }

  local opts
  opts=$(awk -v m="$mnt" '$1 !~ /^#/ && $2 == m { print $4; exit }' "$fstab")
  if [[ ",$opts," == *",x-systemd.automount,"* ]]; then
    unchanged "already on demand"
    return
  fi

  sudo cp -n "$fstab" "$fstab.juliet-orig" &> /dev/null || true
  local tmp
  tmp=$(mktemp "${TMPDIR:-/tmp}/juliet-fstab.XXXXXX") || return
  awk -v m="$mnt" -v add="$EFI_AUTOMOUNT_OPTS" '
    $1 !~ /^#/ && $2 == m && !done { $4 = $4 "," add; done = 1 }
    { print }
  ' OFS='\t' "$fstab" > "$tmp"
  # Keep every other line byte-for-byte: only the changed line is re-joined.
  if ! sudo install -m 644 "$tmp" "$fstab"; then
    rm -f "$tmp"
    bootstrap_error "Failed to update $fstab" \
      "Add $EFI_AUTOMOUNT_OPTS to the options of the $mnt line by hand (original: $fstab.juliet-orig)"
    return
  fi
  rm -f "$tmp"
  sudo systemctl daemon-reload \
    || bootstrap_error "Failed to reload systemd after editing $fstab" "Run: sudo systemctl daemon-reload"
  notice "$mnt mounts on first use from the next boot."
}

setup-efi-automount-applicable() { is-gentoo && efi-fstab-mountpoint > /dev/null; }

efi-fstab-mountpoint() {
  awk '$1 !~ /^#/ && ($2 == "/efi" || $2 == "/boot/efi") && $3 == "vfat" { print $2; f = 1; exit }
    END { exit !f }' /etc/fstab 2> /dev/null
}

# Gentoo's x86-64-v3 binhost (etc/portage/binrepos-gentoo.conf), on CPUs the
# dynamic loader says can run it. Nothing is reinstalled now: packages move to
# v3 builds as they update. To switch everything at once, rebuild @world.
setup-binhost-v3() {
  substep "Pointing Portage at the x86-64-v3 binhost..."
  install-system-file "$JULIET_DIR/etc/portage/binrepos-gentoo.conf" \
    /etc/portage/binrepos.conf/gentoo.conf
  case $? in
    1) unchanged "already x86-64-v3" ;;
    0) notice "New binary packages are x86-64-v3 builds; installed ones switch as they update." ;;
  esac
}

setup-binhost-v3-applicable() {
  is-gentoo || return 1
  if ! cpu-supports-x86-64-v3; then
    NA_REASON="this CPU can't run x86-64-v3"
    return 1
  fi
  [[ ! -e /etc/portage/binrepos.conf || -d /etc/portage/binrepos.conf ]] || {
    NA_REASON="/etc/portage/binrepos.conf is a file, not a directory"
    return 1
  }
}

# glibc's loader lists the ISA levels it would load libraries for, and marks
# the ones this CPU supports.
cpu-supports-x86-64-v3() {
  local ld
  for ld in /lib64/ld-linux-x86-64.so.2 /lib/ld-linux-x86-64.so.2; do
    [[ -x "$ld" ]] || continue
    "$ld" --help 2> /dev/null | grep -qE 'x86-64-v3 \(supported' && return 0
  done
  return 1
}

# Compressed swap in RAM (etc/zram/zram-generator.conf) and the sysctls that
# suit it (etc/sysctl/99-juliet-zram.conf). zram-generator comes from the
# Portagefile.
setup-zram() {
  substep "Setting up zram swap..."
  local rc changed=0
  install-system-file "$JULIET_DIR/etc/zram/zram-generator.conf" /etc/systemd/zram-generator.conf
  rc=$?
  (( rc == 2 )) && return
  (( rc == 0 )) && changed=1
  install-system-file "$JULIET_DIR/etc/sysctl/99-juliet-zram.conf" /etc/sysctl.d/99-juliet-zram.conf
  rc=$?
  (( rc == 2 )) && return
  (( rc == 0 )) && changed=1

  if (( ! changed )) && swapon --noheadings --show=NAME 2> /dev/null | grep -q '^/dev/zram0$'; then
    unchanged "zram0 swap active"
    return
  fi

  sudo sysctl --quiet --load=/etc/sysctl.d/99-juliet-zram.conf > /dev/null \
    || bootstrap_error "Failed to apply the zram sysctls" "Run: sudo sysctl --load=/etc/sysctl.d/99-juliet-zram.conf"
  sudo systemctl daemon-reload || true
  # The generator only sizes a device it creates; restart picks up a new size.
  sudo systemctl restart systemd-zram-setup@zram0.service \
    || bootstrap_error "Failed to start zram swap" \
      "Check: systemctl status systemd-zram-setup@zram0.service (reboot also applies it)"
}

setup-zram-applicable() {
  is-gentoo || return 1
  if ! portage-installed sys-apps/zram-generator; then
    NA_REASON="sys-apps/zram-generator isn't installed yet (juliet-bootstrap --enable=portage)"
    return 1
  fi
}

# /var/tmp/portage on tmpfs (etc/systemd/var-tmp-portage.mount). Mounting over
# a build in progress would hide its files, so with emerge running the unit is
# only enabled, and it mounts on the next boot.
setup-portage-tmpfs() {
  local unit=var-tmp-portage.mount rc
  substep "Moving Portage builds to RAM..."
  install-system-file "$JULIET_DIR/etc/systemd/$unit" "/etc/systemd/system/$unit"
  rc=$?
  (( rc == 2 )) && return
  if (( rc == 1 )) && systemctl is-enabled --quiet "$unit" 2> /dev/null \
    && systemctl is-active --quiet "$unit" 2> /dev/null; then
    unchanged "mounted"
    return
  fi

  sudo systemctl daemon-reload || true
  if pgrep -x emerge > /dev/null || pgrep -f 'python.*emerge' > /dev/null; then
    sudo systemctl enable "$unit" \
      || { bootstrap_error "Failed to enable $unit" "Run: sudo systemctl enable $unit"; return; }
    notice "emerge is running, so Portage builds move to RAM from the next boot."
    return
  fi
  if (( rc == 0 )) && systemctl is-active --quiet "$unit" 2> /dev/null; then
    # A changed size or owner: restart so it applies.
    sudo systemctl enable "$unit" && sudo systemctl restart "$unit"
  else
    sudo systemctl enable --now "$unit"
  fi || bootstrap_error "Failed to mount /var/tmp/portage on tmpfs" \
    "Run: sudo systemctl enable --now $unit"
}

setup-portage-tmpfs-applicable() { is-gentoo && [[ -d /var/tmp ]]; }

# The "performance" power profile on desktops: the CPU ramps up faster and
# turbo is held more readily. Set once, so a later pick in noctalia's power
# widget isn't overwritten by the next bootstrap; laptops are left on balanced.
POWER_PROFILE_MARKER="${XDG_STATE_HOME:-$HOME/.local/state}/juliet/power-profile-performance"

setup-power-profile() {
  substep "Setting the performance power profile..."
  if [[ -f "$POWER_PROFILE_MARKER" ]]; then
    unchanged "set before; change it from the power widget"
    return
  fi
  if ! powerprofilesctl set performance; then
    bootstrap_error "Failed to set the performance power profile" "Run: powerprofilesctl set performance"
    return
  fi
  mkdir -p "$(dirname "$POWER_PROFILE_MARKER")" && touch "$POWER_PROFILE_MARKER"
}

setup-power-profile-applicable() {
  is-gentoo || return 1
  if has-battery; then
    NA_REASON="laptop: stays on balanced"
    return 1
  fi
  command -v powerprofilesctl &> /dev/null \
    && systemctl is-active --quiet power-profiles-daemon.service 2> /dev/null
}
