# shellcheck shell=bash disable=SC2034  # globals are shared across modules
# Sourced by bin/juliet-bootstrap (never run directly).
# desktop (Gentoo): greeter, system services, hyprlock's PAM file, the nvidia
# driver on machines with the GPU, input remap, and the Goodix fingerprint driver
# on machines with the reader.

category desktop log "🖥️ Configuring desktop..." "Configure desktop?" \
  setup-sddm setup-desktop-services setup-hyprlock-pam \
  setup-nvidia setup-nvidia-kms setup-nvidia-powermgmt setup-keyd setup-fingerprint

setup-sddm() {
  if ! is-linux; then
    return
  fi

  if ! command -v sddm &> /dev/null; then
    return
  fi

  # Gentoo's sddm defaults to an X11 greeter; run it on Wayland under weston's
  # kiosk shell (weston[kiosk] is in the Portagefile).
  substep "Configuring the sddm Wayland greeter..."
  install-system-file "$JULIET_DIR/etc/sddm/gentoo-wayland.conf" /etc/sddm.conf.d/juliet-wayland.conf
  [[ $? -eq 1 ]] && unchanged "already configured"
  if ! command -v weston &> /dev/null; then
    warn "weston is missing — the sddm greeter can't start. Run: juliet-bootstrap --enable=portage"
  fi

  # Make sddm the active display manager. display-manager.service is a symlink to
  # whichever DM is enabled, so enabling sddm repoints it.
  if [[ "$(basename "$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null)" 2>/dev/null)" != "sddm.service" ]]; then
    substep "Making sddm the display manager..."
    sudo systemctl enable sddm.service \
      || bootstrap_error "Failed to enable sddm.service" \
        "Enable it manually before rebooting: sudo systemctl enable sddm.service"
  fi

  substep "Setting up SDDM theme..."

  THEME_SRC="$HOME/.config/Juliet/etc/sddm-themes/juliet"
  THEME_DEST="/usr/share/sddm/themes/juliet"

  if [[ ! -d "$THEME_SRC" ]]; then
    unchanged "no theme in repo"
    return
  fi

  # The theme renders solid black by default, matching the hyprlock lock
  # screen, so this wallpaper is unused until theme.conf sets
  # `background=background.png`. Copied anyway so making that switch is a
  # one-word edit rather than a hunt for the file.
  local wallpaper="$HOME/.config/Juliet/etc/wallpaper/my-neighbor-totoro-sunflowers.png"

  # Recopy only when the installed theme differs from the repo's.
  if diff -rq --exclude=background.png "$THEME_SRC" "$THEME_DEST" &> /dev/null \
    && cmp -s "$wallpaper" "$THEME_DEST/background.png"; then
    unchanged "theme up to date"
  else
    substep "Installing Juliet SDDM theme..."
    sudo rm -rf "$THEME_DEST"
    sudo cp -r "$THEME_SRC" "$THEME_DEST"
    sudo cp "$wallpaper" "$THEME_DEST/background.png"
    sudo chmod -R 755 "$THEME_DEST"
    sudo find "$THEME_DEST" -type f -exec chmod 644 {} \;
  fi

  # Select the theme. Written whenever the content differs rather than only when
  # the file is absent: a create-once guard can't converge if the file drifts
  # (hand-edited, or left over from an earlier theme name), which would leave the
  # theme installed but not actually selected.
  # CursorTheme is what exports XCURSOR_THEME into the greeter, and without it
  # the login screen has no visible mouse pointer at all. The greeter runs under
  # `weston --shell=kiosk` (etc/sddm/gentoo-wayland.conf), and on Wayland the pointer
  # image is drawn entirely by the client — weston's kiosk shell paints no
  # fallback — so a greeter that can't load a cursor theme renders nothing while
  # the mouse still works.
  # The selection itself lives in etc/sddm/juliet.conf.
  substep "Configuring SDDM to use the Juliet theme..."
  install-system-file "$JULIET_DIR/etc/sddm/juliet.conf" /etc/sddm.conf.d/juliet.conf
  [[ $? -eq 1 ]] && unchanged "already selected"

  # The cursor theme named above has to actually exist for the greeter, which
  # runs as the sddm user and only searches system icon dirs.
  if [[ ! -d /usr/share/icons/Adwaita/cursors ]]; then
    warn "Cursor theme Adwaita is missing — the greeter will have an invisible mouse pointer. Install x11-themes/adwaita-icon-theme."
  fi
}

# keyd gives the Super key (leftmeta) a dual role: hold = the Mod modifier for
# niri, tap = F13 (bound to toggle the noctalia Control Center). keyd is a root
# daemon that reads /etc/keyd, so its config can't be a stow symlink in $HOME —
# copy the tracked config in and (re)load the service instead.
setup-keyd() {
  if ! is-linux; then
    return
  fi

  # keyd comes from the Portagefile (packages step); skip cleanly if it isn't
  # here.
  if ! command -v keyd &> /dev/null; then
    return
  fi
  substep "Setting up keyd (dual-role Super: hold=Mod, tap=noctalia menu)..."

  # ::guru's keyd ebuild ships an OpenRC script but may not ship upstream's
  # systemd unit; supply it only when systemd has none.
  if ! systemctl cat keyd.service &> /dev/null; then
    install-system-file "$JULIET_DIR/etc/keyd/keyd.service" /etc/systemd/system/keyd.service
    sudo systemctl daemon-reload
  fi

  # keyd re-emits the built-in keyboard through its own virtual device, which
  # libinput treats as external, so niri's disable-while-typing never pauses
  # the touchpad. This quirk marks keyd's keyboard internal. libinput reads
  # quirks when a device appears, so it applies at the next login.
  if install-system-file "$JULIET_DIR/etc/libinput/local-overrides.quirks" \
    /etc/libinput/local-overrides.quirks; then
    notice "Log out and back in for touchpad disable-while-typing to apply."
  fi

  install-system-file "$JULIET_DIR/etc/keyd/default.conf" /etc/keyd/default.conf
  local rc=$?
  (( rc == 2 )) && return

  if (( rc == 1 )) \
    && systemctl is-enabled --quiet keyd && systemctl is-active --quiet keyd; then
    unchanged "config current, service running"
    return
  fi

  sudo systemctl enable --now keyd \
    || bootstrap_error "Failed to enable the keyd service" \
      "Enable it manually: sudo systemctl enable --now keyd"
  # Re-runs: pick up config changes without a restart (no-op on first enable).
  sudo keyd reload &> /dev/null || true
}

# An NVIDIA GPU: PCI vendor 0x10de with a display class (0x03xxxx). Read from
# sysfs rather than lspci so this doesn't depend on pciutils. The HDMI audio
# function on the same card (class 0x0403) doesn't count.
has-nvidia-gpu() {
  local dev
  for dev in /sys/bus/pci/devices/*/; do
    if [[ "$(cat "$dev/vendor" 2>/dev/null)" == "0x10de" \
      && "$(cat "$dev/class" 2>/dev/null)" == 0x03* ]]; then
      return 0
    fi
  done
  return 1
}

# The Goodix 27c6:533c fingerprint reader (as in the XPS 15 9500). Read from
# sysfs rather than lsusb so this doesn't depend on usbutils.
has-goodix-533c() {
  local dev
  for dev in /sys/bus/usb/devices/*/; do
    if [[ "$(cat "$dev/idVendor" 2>/dev/null)" == "27c6" \
      && "$(cat "$dev/idProduct" 2>/dev/null)" == "533c" ]]; then
      return 0
    fi
  done
  return 1
}

# A laptop: the kernel lists a battery (BAT0, BAT1, ...) under power_supply.
has-battery() {
  local supply
  for supply in /sys/class/power_supply/BAT*; do
    [[ -e "$supply" ]] && return 0
  done
  return 1
}

# Sleep stays on s2idle, on purpose. The XPS 15 9500's firmware also lists S3
# ("deep" in /sys/power/mem_sleep), which would draw less asleep, but the
# machine never came back from it: a trial on 2026-11-27 (kernel 7.2.13,
# nvidia 615.78) logged "PM: suspend entry (deep)" and nothing after, and
# needed a hard power-off. Don't set mem_sleep_default=deep here.
# bin/sleep-drain-log (journalctl -t sleep-drain) records what each s2idle
# sleep costs.

setup-sddm-applicable() { is-linux && command -v sddm &> /dev/null; }

setup-nvidia-applicable() { is-linux && has-nvidia-gpu; }

setup-nvidia-kms-applicable() { is-gentoo && has-nvidia-gpu; }

setup-nvidia-powermgmt-applicable() { is-gentoo && has-nvidia-gpu && has-battery; }

setup-desktop-services-applicable() { is-gentoo; }

setup-hyprlock-pam-applicable() { is-gentoo && command -v hyprlock &> /dev/null; }

setup-keyd-applicable() { is-linux && command -v keyd &> /dev/null; }

setup-fingerprint-applicable() { is-gentoo && has-goodix-533c; }

# The nvidia driver from ::gentoo, built against the running dist-kernel. With
# USE=dist-kernel the package depends on the kernel's exact subslot, so every
# gentoo-kernel-bin upgrade rebuilds it in the same emerge. The driver's device nodes are created
# group video (NVreg_DeviceFileGID in its modprobe.d file), so the desktop user
# needs that group or CUDA/NVENC fail with permission errors.
setup-nvidia() {
  if portage-installed x11-drivers/nvidia-drivers; then
    unchanged "nvidia driver installed"
  else
    _step_close
    rlog "Emerging x11-drivers/nvidia-drivers..."
    if ! juliet-emerge --noreplace --verbose x11-drivers/nvidia-drivers; then
      bootstrap_error "Failed to emerge x11-drivers/nvidia-drivers" \
        "Retry: sudo emerge --ask x11-drivers/nvidia-drivers"
      return
    fi
    notice "Reboot to load the nvidia driver."
  fi

  if ! portageq envvar USE 2> /dev/null | tr ' ' '\n' | grep -qx dist-kernel; then
    warn "USE=dist-kernel isn't set globally — nvidia-drivers won't rebuild with kernel upgrades."
    warn "Add it to USE in /etc/portage/make.conf, or run 'emerge @module-rebuild' after each kernel upgrade."
  fi

  local user
  user=$(id -un)
  if ! id -nG "$user" | tr ' ' '\n' | grep -qx video; then
    substep "Adding $user to the video group (nvidia device nodes)..."
    sudo usermod -aG video "$user" \
      || bootstrap_error "Failed to add $user to the video group" "Run: sudo usermod -aG video $user"
    notice "Log out and back in for the video group to apply."
  fi
}

# nvidia-drm KMS and its framebuffer console, on the kernel command line. Recent
# drivers default both on, but niri needs them and the kernel parameter is the
# one place that wins over any modprobe.d file, so state them anyway. GRUB reads them from
# GRUB_CMDLINE_LINUX in /etc/default/grub, which is edited in place (Gentoo's
# GRUB has no /etc/default/grub.d).
#
# grub-mkconfig rewrites the whole menu, and since GRUB 2.06 it leaves os-prober
# off unless GRUB_DISABLE_OS_PROBER=false — so regenerating without that line
# would silently drop the Windows entry on this dual-boot machine. It's set
# here before every regeneration.
NVIDIA_KERNEL_PARAMS=(nvidia-drm.modeset=1 nvidia-drm.fbdev=1)

setup-nvidia-kms() {
  is-gentoo || return 0
  local grub=/etc/default/grub cfg=/boot/grub/grub.cfg
  substep "Adding nvidia-drm KMS to the kernel command line..."
  if [[ ! -f "$grub" ]]; then
    skip "no $grub (not GRUB?) — add ${NVIDIA_KERNEL_PARAMS[*]} to your bootloader by hand"
    return
  fi

  local current absent="" param
  # shellcheck disable=SC1090  # sourcing the machine's own grub defaults
  current=$( (source "$grub" 2> /dev/null; printf '%s' "${GRUB_CMDLINE_LINUX:-}") )
  for param in "${NVIDIA_KERNEL_PARAMS[@]}"; do
    [[ " $current " == *" $param "* ]] || absent+="${absent:+ }$param"
  done
  local prober_ok="false"
  grep -qE '^[[:space:]]*GRUB_DISABLE_OS_PROBER=("|'"'"')?false' "$grub" && prober_ok="true"

  # Done only once the generated menu carries the params too: an earlier run
  # may have edited $grub and then stopped before regenerating.
  local cfg_ok="true"
  for param in "${NVIDIA_KERNEL_PARAMS[@]}"; do
    sudo grep -qF -- "$param" "$cfg" 2> /dev/null || cfg_ok="false"
  done
  if [[ -z "$absent" && "$prober_ok" == "true" && "$cfg_ok" == "true" ]]; then
    unchanged "already on the command line"
    return
  fi

  # The package-owned original, once, so a bad edit is fixable from a rescue shell.
  sudo cp -n "$grub" "$grub.juliet-orig" &> /dev/null || true

  if [[ -n "$absent" ]]; then
    local new="${current:+$current }$absent" escaped
    escaped=$(printf '%s' "$new" | sed 's/[\\&|]/\\&/g')
    if grep -qE '^[[:space:]]*GRUB_CMDLINE_LINUX=' "$grub"; then
      sudo sed -i -E "s|^[[:space:]]*GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"$escaped\"|" "$grub"
    else
      printf 'GRUB_CMDLINE_LINUX="%s"\n' "$new" | sudo tee -a "$grub" > /dev/null
    fi || { bootstrap_error "Failed to edit $grub" \
      "Add ${NVIDIA_KERNEL_PARAMS[*]} to GRUB_CMDLINE_LINUX by hand, then: sudo grub-mkconfig -o $cfg"; return; }
  fi

  if [[ "$prober_ok" != "true" ]]; then
    if grep -qE '^[[:space:]]*#?[[:space:]]*GRUB_DISABLE_OS_PROBER=' "$grub"; then
      sudo sed -i -E 's|^[[:space:]]*#?[[:space:]]*GRUB_DISABLE_OS_PROBER=.*|GRUB_DISABLE_OS_PROBER=false|' "$grub"
    else
      printf 'GRUB_DISABLE_OS_PROBER=false\n' | sudo tee -a "$grub" > /dev/null
    fi
  fi

  regenerate-grub-cfg nvidia-kms || return
  notice "nvidia-drm KMS applies on the next boot."
}

# Regenerate /boot/grub/grub.cfg after an edit to /etc/default/grub. The new
# menu is built beside the old one and only swapped in if it still boots
# Windows whenever the old one did; it never regenerates without os-prober,
# since the new menu would lose Windows. $1 is the step to re-run after a fix.
# Returns non-zero (already reported) when grub.cfg was left as it was.
regenerate-grub-cfg() {
  local step="$1" grub=/etc/default/grub cfg=/boot/grub/grub.cfg
  if ! command -v os-prober &> /dev/null; then
    bootstrap_error "os-prober isn't installed, so grub.cfg wasn't regenerated (it would drop Windows)" \
      "Run: sudo emerge sys-boot/os-prober && juliet-bootstrap --enable=$step"
    return 1
  fi
  if ! sudo test -d "$(dirname "$cfg")"; then
    bootstrap_error "$(dirname "$cfg") doesn't exist — is /boot mounted?" \
      "Mount it, then run: sudo grub-mkconfig -o $cfg"
    return 1
  fi

  local new_cfg="$cfg.juliet-new"
  if ! { sudo -v && spin "Generating a new $cfg..." sudo -n grub-mkconfig -o "$new_cfg"; }; then
    sudo rm -f "$new_cfg"
    bootstrap_error "grub-mkconfig failed — $cfg is unchanged" \
      "Fix $grub (original saved as $grub.juliet-orig), then: sudo grub-mkconfig -o $cfg"
    return 1
  fi
  if sudo grep -qi windows "$cfg" 2> /dev/null && ! sudo grep -qi windows "$new_cfg"; then
    sudo rm -f "$new_cfg"
    bootstrap_error "The regenerated grub.cfg had no Windows entry — kept the old $cfg" \
      "Check os-prober finds Windows (sudo os-prober), then: juliet-bootstrap --enable=$step"
    return 1
  fi
  sudo mv -f "$new_cfg" "$cfg" \
    || { bootstrap_error "Failed to move $new_cfg into place" "Run: sudo mv $new_cfg $cfg"; return 1; }
}

# Let the nvidia GPU power off when idle (Runtime D3). By default it stays on from
# boot on a laptop, even with nothing using it, which costs battery and heat. It
# takes both files: the modprobe option turns RTD3 on in the driver, and the udev
# rule lets the kernel suspend the device. 0x02 needs Turing or newer; where the
# hardware doesn't support it, the driver leaves it off.
#
# nvidia isn't in the initramfs, so no dracut run is needed, only a reboot.
setup-nvidia-powermgmt() {
  is-gentoo || return 0
  substep "Letting the nvidia GPU power down when idle..."
  local pair changed=0
  for pair in \
    "etc/modprobe/juliet-nvidia-pm.conf:/etc/modprobe.d/juliet-nvidia-pm.conf" \
    "etc/udev/80-juliet-nvidia-pm.rules:/etc/udev/rules.d/80-juliet-nvidia-pm.rules"; do
    install-system-file "$JULIET_DIR/${pair%%:*}" "${pair#*:}"
    case $? in
      0) changed=1 ;;
      2) return ;;
    esac
  done
  if (( changed )); then
    notice "Reboot to let the nvidia GPU power down when idle."
  else
    unchanged "already set"
  fi
}

# Gentoo enables nothing on install, and its packages don't apply systemd
# presets: NetworkManager and bluetoothd stay off, and PipeWire's user units
# have to be enabled per user (its ebuild says as much). sddm is enabled by setup-sddm. power-profiles-daemon backs
# noctalia's power_profile widget.
GENTOO_SYSTEM_SERVICES=(NetworkManager.service bluetooth.service power-profiles-daemon.service)
# wireplumber.service needs --force: it claims an alias another session manager
# may already hold (pipewire's elog prescribes exactly this).
# gcr-ssh-agent: the SSH agent that remembers key passphrases in the login keyring
# (fish/initializers/ssh-linux.fish points shells at it).
GENTOO_USER_UNITS=(pipewire.socket pipewire-pulse.socket wireplumber.service gcr-ssh-agent.socket)
# Network stacks that duplicate NetworkManager. A Gentoo systemd stage enables
# systemd-networkd and its wait-online service even though it manages no link
# here; disabled by setup-desktop-services once NetworkManager is up.
GENTOO_RIVAL_NETWORK_UNITS=(dhcpcd.service systemd-networkd-wait-online.service
  systemd-networkd.service systemd-networkd.socket systemd-networkd-varlink.socket
  systemd-networkd-varlink-metrics.socket systemd-networkd-resolve-hook.socket)

setup-desktop-services() {
  is-gentoo || return 0
  substep "Enabling desktop services..."
  local unit changed=0
  for unit in "${GENTOO_SYSTEM_SERVICES[@]}"; do
    if ! systemctl cat "$unit" &> /dev/null; then
      warn "$unit isn't installed — run: juliet-bootstrap --enable=portage"
      continue
    fi
    systemctl is-enabled --quiet "$unit" && continue
    changed=1
    sudo systemctl enable --now "$unit" \
      || bootstrap_error "Failed to enable $unit" "Run: sudo systemctl enable --now $unit"
  done

  # Two network managers fight over the interfaces, and a second wait-online
  # service holds up boot for nothing. Once NetworkManager is running it owns
  # the network, so the others are turned off then — never before, or
  # bootstrap would drop the connection the install set up.
  local nm_up=false
  systemctl is-active --quiet NetworkManager.service 2> /dev/null && nm_up=true
  local -a rivals=()
  for unit in "${GENTOO_RIVAL_NETWORK_UNITS[@]}"; do
    { systemctl is-enabled --quiet "$unit" || systemctl is-active --quiet "$unit"; } 2> /dev/null \
      && rivals+=("$unit")
  done
  if (( ${#rivals[@]} )) && [[ "$nm_up" != true ]]; then
    warn "${rivals[*]} enabled alongside NetworkManager. Once NetworkManager has the network: juliet-bootstrap --enable=desktop-services"
  elif (( ${#rivals[@]} )); then
    # One call, so systemd stops the sockets and the service together: stopped
    # one at a time, a socket still listening starts networkd straight back up.
    changed=1
    sudo systemctl disable --now "${rivals[@]}" &> /dev/null \
      || bootstrap_error "Failed to disable ${rivals[*]}" "Run: sudo systemctl disable --now ${rivals[*]}"
  fi

  if ! systemctl --user show-environment &> /dev/null; then
    bootstrap_error "No systemd user session, so the user units (PipeWire, SSH agent) weren't enabled" \
      "Log in on a TTY or the desktop, then: juliet-bootstrap --enable=desktop-services"
    return
  fi
  for unit in "${GENTOO_USER_UNITS[@]}"; do
    systemctl --user is-enabled --quiet "$unit" 2> /dev/null && continue
    changed=1
    systemctl --user --force enable --now "$unit" \
      || bootstrap_error "Failed to enable the $unit user unit" \
        "Run: systemctl --user --force enable --now $unit"
  done
  (( changed )) || unchanged "all enabled"
}

# hyprlock authenticates through /etc/pam.d/hyprlock; without that file it can
# never accept a password, so the lock screen can't be unlocked. Upstream's
# build installs one, but the ::hyproverlay ebuild isn't guaranteed to, so
# supply one only when it's missing.
setup-hyprlock-pam() {
  is-gentoo || return 0
  substep "Checking hyprlock's PAM file..."
  if [[ -f /etc/pam.d/hyprlock ]]; then
    unchanged "present"
    return
  fi
  install-system-file "$JULIET_DIR/etc/pam/hyprlock-gentoo" /etc/pam.d/hyprlock
}

# The Goodix 27c6:533c reader is match-on-chip, and libfprint's open drivers
# don't cover it: without Goodix's proprietary TOD (Touch OEM Driver) blob,
# fprintd reports "No devices available". ::gentoo has libfprint[tod] and
# fprintd but not the blob, so its ebuild lives in a small overlay tracked in
# etc/portage/overlay and copied to /var/db/repos/juliet (root-owned, outside
# $HOME, where Portage's own user can read it). The Portage settings are files
# of their own (juliet-fingerprint) rather than lines in the Portagefile, so
# machines without the reader never get them.
#
# Lock screen only: hyprlock asks fprintd itself, alongside the password box.
# Don't add pam_fprintd to /etc/pam.d. hyprlock, sddm and sudo all share
# system-auth, and a typed password would then wait on the reader.
setup-fingerprint() {
  is-gentoo || return 0
  substep "Setting up the Goodix fingerprint reader..."
  local overlay="$JULIET_DIR/etc/portage/overlay" conf="$JULIET_DIR/etc/portage/fingerprint"
  local file kind
  local -a files
  # Listed up front: sudo inside a `while read` loop can swallow its stdin.
  mapfile -t files < <(find "$overlay" -type f)
  for file in "${files[@]}"; do
    install-system-file "$file" "/var/db/repos/juliet/${file#"$overlay"/}"
    (( $? == 2 )) && return
  done

  for kind in package.accept_keywords package.use package.license; do
    install-portage-file "$conf/$kind" "$kind" juliet-fingerprint
    (( $? == 2 )) && return
  done
  install-portage-file "$conf/repos.conf" repos.conf juliet-fingerprint.conf
  (( $? == 2 )) && return

  # Not sys-auth/libfprint: portage-installed's glob would match the blob's
  # package too (libfprint-2-tod1-goodix), which depends on it anyway.
  if portage-installed sys-auth/fprintd && portage-installed sys-auth/libfprint-2-tod1-goodix; then
    unchanged "driver installed"
    return
  fi

  _step_close
  rlog "Emerging fprintd and the Goodix driver..."
  if ! juliet-emerge --noreplace --verbose sys-auth/fprintd sys-auth/libfprint-2-tod1-goodix; then
    bootstrap_error "Failed to emerge the fingerprint driver" \
      "Retry: juliet-bootstrap --enable=fingerprint"
    return
  fi
  # fprintd looks for drivers only when it starts, and D-Bus starts it on
  # demand, so stopping a running one is enough.
  sudo systemctl stop fprintd.service &> /dev/null || true
  notice "Enroll a finger with: fprintd-enroll"
}
