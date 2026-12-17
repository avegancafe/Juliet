# shellcheck shell=bash disable=SC2034  # globals are shared across modules
# Sourced by bin/juliet-bootstrap (never run directly).
# desktop (Fedora, Gentoo): greeter, input remap, Plasma removal, drivers for
# hardware that is detected (nvidia GPU, Goodix fingerprint reader), battery
# power settings on laptops, and on Gentoo the system services and PAM file that
# Fedora's packages set up on their own.

# Order matters here: sddm must become the display manager before deplasma
# removes plasma-login-manager (or there's no way to log in), and fingerprint
# edits /etc/pam.d/sddm, which is only worth doing once sddm is the DM.
category desktop log "🖥️ Configuring desktop..." "Configure desktop?" \
  setup-sddm setup-deplasma setup-desktop-services setup-hyprlock-pam \
  setup-nvidia setup-nvidia-kms setup-nvidia-secureboot \
  setup-nvidia-powermgmt setup-battery-profile setup-keyd setup-fingerprint

setup-sddm() {
  if ! is-linux; then
    return
  fi

  if ! command -v sddm &> /dev/null; then
    return
  fi

  if is-gentoo; then
    # Gentoo's sddm defaults to an X11 greeter; run it on Wayland under
    # weston's kiosk shell (weston[kiosk] is in the Portagefile), which is what
    # Fedora's sddm-wayland-generic package configures.
    substep "Configuring the sddm Wayland greeter..."
    install-system-file "$JULIET_DIR/etc/sddm/gentoo-wayland.conf" /etc/sddm.conf.d/juliet-wayland.conf
    [[ $? -eq 1 ]] && unchanged "already configured"
    if ! command -v weston &> /dev/null; then
      warn "weston is missing — the sddm greeter can't start. Run: juliet-bootstrap --enable=portage"
    fi
  fi

  # sddm needs a Wayland greeter session to launch niri. Every provider of
  # sddm-greeter-displayserver conflicts with every other one, so this can't
  # live in the DNFfile: the KDE spin preinstalls sddm-wayland-plasma, and
  # asking for sddm-wayland-generic on top of it makes the whole transaction
  # unresolvable. Any provider works for our purposes, so only install the
  # generic one when the machine has none.
  if is-fedora && ! rpm -q --whatprovides sddm-greeter-displayserver &> /dev/null; then
    substep "Installing sddm Wayland greeter session..."
    sudo dnf install -y sddm-wayland-generic \
      || bootstrap_error "Failed to install sddm-wayland-generic" \
        "Install it manually: sudo dnf install sddm-wayland-generic"
  fi

  # Make sddm the active display manager. Fedora's KDE spin installs
  # plasma-login-manager (plasmalogin.service) and enables it; this machine
  # runs niri, so sddm takes over as the greeter. display-manager.service is a
  # symlink to whichever DM is enabled, so enabling sddm repoints it.
  # This must happen BEFORE setup-deplasma removes plasma-login-manager,
  # otherwise the box is left with no way to log in graphically.
  if [[ "$(basename "$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null)" 2>/dev/null)" != "sddm.service" ]]; then
    substep "Making sddm the display manager..."
    if systemctl list-unit-files plasmalogin.service &> /dev/null; then
      sudo systemctl disable plasmalogin.service &> /dev/null || true
    fi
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
  # `weston --shell=kiosk` (sddm-wayland-generic), and on Wayland the pointer
  # image is drawn entirely by the client — weston's kiosk shell paints no
  # fallback — so a greeter that can't load a cursor theme renders nothing while
  # the mouse still works. The KDE spin's kde_settings.conf used to supply this;
  # setup-deplasma takes that file with it, so Juliet has to own it now.
  # The selection itself lives in etc/sddm/juliet.conf.
  substep "Configuring SDDM to use the Juliet theme..."
  install-system-file "$JULIET_DIR/etc/sddm/juliet.conf" /etc/sddm.conf.d/juliet.conf
  [[ $? -eq 1 ]] && unchanged "already selected"

  # The cursor theme named above has to actually exist for the greeter, which
  # runs as the sddm user and only searches system icon dirs.
  if [[ ! -d /usr/share/icons/Adwaita/cursors ]]; then
    warn "Cursor theme Adwaita is missing — the greeter will have an invisible mouse pointer. Install adwaita-cursor-theme."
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

  # keyd comes from the DNFfile / Portagefile (packages step); skip cleanly if
  # it isn't here.
  if ! command -v keyd &> /dev/null; then
    return
  fi
  substep "Setting up keyd (dual-role Super: hold=Mod, tap=noctalia menu)..."

  # ::guru's keyd ebuild ships an OpenRC script but may not ship upstream's
  # systemd unit; supply it only when systemd has none.
  if is-gentoo && ! systemctl cat keyd.service &> /dev/null; then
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

# The Goodix 27c6:533c reader (as in the XPS 15 9500) is a match-on-chip sensor that
# Fedora's libfprint cannot drive: the open goodixmoc driver doesn't cover the
# 53xc family, so a stock install enumerates the hardware fine but fprintd still
# reports "No devices available". The only working driver is Goodix's
# proprietary TOD (Touch OEM Driver) blob, and that needs libfprint rebuilt with
# TOD support — a package that REPLACES Fedora's stock libfprint.
#
# Two COPRs, deliberately, because neither is complete on its own:
#   antiderivative/libfprint-tod-goodix-0.0.9 supplies libfprint-tod, genuinely
#     rebuilt for f44. Its own goodix package is excluded: that one is the 550a
#     driver, whose device table covers 5117/5381/5750 but NOT 533c.
#   manciukic/libfprint-tod-goodix supplies libfprint-tod-goodix 0.0.6, the
#     "53xc" blob that does list 27c6:533c. Its libfprint-tod is excluded: that
#     chroot only ever got fc40 binaries forked forward to f44.
# Pairing the two is safe — the blob links against nothing but
# libfprint-2-tod.so.1 and glibc, so the fc40 build runs fine on the fc44 core.
# The excludepkgs pins matter beyond first install: without them a later `dnf
# upgrade` pulls goodix 0.0.9 over 0.0.6 and silently kills the sensor.
#
# To undo all of this:
#   sudo dnf swap libfprint-tod libfprint
#   sudo dnf copr disable antiderivative/libfprint-tod-goodix-0.0.9
#   sudo dnf copr disable manciukic/libfprint-tod-goodix
# The fingerprint COPRs are enabled here rather than in the DNFfile because
# they only belong on machines with the sensor. sync-copr-repos counts them as
# declared on such machines so it doesn't flag them as strays.
FINGERPRINT_COPRS=(antiderivative/libfprint-tod-goodix-0.0.9 manciukic/libfprint-tod-goodix)

# Read from sysfs rather than lsusb so this doesn't depend on usbutils.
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

setup-fingerprint() {
  if ! is-fedora; then
    return
  fi

  # Only meaningful on hardware carrying this exact sensor.
  if ! has-goodix-533c; then
    return
  fi

  if ! rpm -q libfprint-tod-goodix &> /dev/null; then
    substep "Installing the Goodix TOD fingerprint driver..."

    local repo
    for repo in "${FINGERPRINT_COPRS[@]}"; do
      if ! dnf copr list 2>/dev/null | grep -q "$repo"; then
        sudo dnf copr enable -y "$repo" \
          || bootstrap_error "Failed to enable COPR $repo" \
            "Enable it manually: sudo dnf copr enable -y $repo"
      fi
    done

    # Pin each COPR to the half it is authoritative for. The repo files are
    # located by their baseurl rather than by filename so this doesn't depend on
    # how dnf spells the generated _copr:... filename.
    local pin_repo pin_excludes repo_file
    for pin_repo in \
      "antiderivative/libfprint-tod-goodix-0.0.9=libfprint-tod-goodix" \
      "manciukic/libfprint-tod-goodix=libfprint-tod,libfprint-tod-devel"; do
      pin_excludes="${pin_repo#*=}"
      pin_repo="${pin_repo%%=*}"
      repo_file="$(grep -rlsF "results/${pin_repo}/" /etc/yum.repos.d/ 2>/dev/null | head -1)"
      if [[ -z "$repo_file" ]]; then
        bootstrap_error "Could not find the .repo file for COPR $pin_repo" \
          "Add 'excludepkgs=$pin_excludes' to it by hand under /etc/yum.repos.d"
        continue
      fi
      if ! grep -q "^excludepkgs=" "$repo_file"; then
        sudo sed -i "/^\[/a excludepkgs=$pin_excludes" "$repo_file" \
          || bootstrap_error "Failed to pin COPR $pin_repo" \
            "Add 'excludepkgs=$pin_excludes' to $repo_file by hand"
      fi
    done

    # libfprint-tod Obsoletes only `libfprint = 1.94.5`, so it does not supersede
    # Fedora's newer libfprint on its own, and the two both own five files
    # (libfprint-2.so.2 among them). swap replaces it in a single transaction
    # instead of failing the install on the file conflict. Nothing but fprintd
    # depends on libfprint, and fprintd needs only the libfprint-2.so.2 soname,
    # which libfprint-tod provides — so the swap is contained.
    if ! rpm -q libfprint-tod &> /dev/null; then
      sudo dnf swap -y libfprint libfprint-tod \
        || bootstrap_error "Failed to swap libfprint for libfprint-tod" \
          "Run it manually: sudo dnf swap -y libfprint libfprint-tod"
    fi
    sudo dnf install -y libfprint-tod-goodix \
      || bootstrap_error "Failed to install libfprint-tod-goodix" \
        "Run it manually: sudo dnf install -y libfprint-tod-goodix"

    # fprintd enumerates drivers at startup, so a daemon already running won't
    # see the new blob. It is D-Bus activated, so stopping is enough: the next
    # call starts a fresh one that picks the driver up.
    sudo systemctl stop fprintd.service &> /dev/null || true
  fi

  # Fingerprint OR password, with neither one slower.
  #
  # Lock screen: hyprlock reads the finger itself over D-Bus while the password
  # box stays live, so its PAM stack must be password-only. The stock
  # `auth include login` reaches system-auth, whose pam_fprintd runs before
  # pam_unix: a typed password would wait on the reader (3 x 30s by default)
  # and fight hyprlock for the device. See etc/pam/hyprlock.
  if command -v hyprlock &> /dev/null; then
    if [[ -f /etc/pam.d/hyprlock ]]; then
      sudo cp -n /etc/pam.d/hyprlock /etc/pam.d/hyprlock.juliet-orig &> /dev/null || true
    fi
    install-system-file "$JULIET_DIR/etc/pam/hyprlock" /etc/pam.d/hyprlock
    [[ $? -eq 1 ]] && unchanged "hyprlock PAM already password-only"
  fi

  # SDDM greeter: password only. SDDM runs exactly one PAM conversation, which
  # starts when you press Enter, so it can never watch the reader and the
  # password box at once: any pam_fprintd line there (even max-tries=1
  # timeout=10, pam_fprintd's floor) makes every typed password wait ~10s.
  # Older bootstraps added that line; strip it. The password-auth stack the
  # greeter includes is already fingerprint-free.
  local pam_sddm="/etc/pam.d/sddm"
  if [[ -f "$pam_sddm" ]] && grep -q 'pam_fprintd\.so' "$pam_sddm"; then
    # Keep a pristine copy: /etc/pam.d/sddm is package-owned, and a botched auth
    # stack is only fixable from a TTY.
    sudo cp -n "$pam_sddm" "$pam_sddm.juliet-orig" &> /dev/null || true
    substep "Removing fingerprint auth from the SDDM greeter (it delays the password)..."
    sudo sed -i '/pam_fprintd\.so/d' "$pam_sddm" \
      || bootstrap_error "Failed to remove pam_fprintd from $pam_sddm" \
        "Delete the pam_fprintd.so line from $pam_sddm by hand"
  fi
}

# Plasma components that are dead weight — or actively harmful — on a machine
# running niri. This box was installed from the Fedora KDE spin, so it carries
# a full Plasma stack it never uses.
#
# The motivating failure: drkonqi (Plasma's crash handler) segfaults outside a
# Plasma session, and systemd-coredump re-invokes it on every crash, forming a
# feedback loop. Left alone it produced 106,222 coredumps / 4.1GB and pinned
# the CPU package at 100°C for ten days (2026-07-15 → 2026-07-25).
#
# SCOPE IS DELIBERATELY LIMITED. plasma-desktop is a dnf *protected* package
# (/etc/dnf/protected.d/plasma-desktop.conf, owned by
# fedora-release-identity-kde-desktop) and it transitively pins
# plasma-workspace, plasma-workspace-libs, plasma-integration,
# plasma-systemsettings, plasma-activities{,-stats}, plasma-keyboard,
# plasma-breeze, plasma-lookandfeel-fedora, polkit-kde and
# xdg-desktop-portal-kde. Removing any of those first requires swapping the
# release identity (`dnf swap fedora-release-identity-kde-desktop
# fedora-release-identity-basic`), which rewrites /usr/lib/os-release and the
# systemd presets. That's a bigger, upgrade-path-affecting change and is
# deliberately NOT done here — the crash loop doesn't need it.
#
# plasma-integration-qt5 is excluded for a different reason: it drags the
# entire Qt5 stack out with it, which would take vlc (a DNFfile package) along.
#
# This list was verified with `dnf remove --assumeno`: 61 packages, ~354MB,
# and no DNFfile package touched. Re-verify the same way before extending it.
PLASMA_CRUFT=(
  plasma-drkonqi              # the crash-looping culprit
  plasma-discover             # + its flatpak/kns/libs/notifier/packagekit subpackages
  plasma-welcome              # + plasma-welcome-fedora
  plasma-disks
  plasma-thunderbolt          # pulls bolt; no TB devices enrolled on noelle
  plasma-vault                # pulls cryfs/gocryptfs/fuse-encfs
  plasma-systemmonitor
  plasma-milou
  plasma-browser-integration
  plasma-print-manager        # + -libs
  plasma-pa
  plasma-nm                   # + 6 VPN applets; pulls openvpn/openconnect/vpnc/
                              # pptp/libreswan. NetworkManager itself is kept,
                              # and noelle has no VPN connections configured.
  plasma-setup
  plasma-desktop-doc
  plasma-workspace-wallpapers
)

# KDE PIM — the spin's mail/calendar/contacts suite. Not Plasma proper, hence a
# separate list, but the same class of leftover.
#
# kalendarac ("Calendar Reminders", from akonadi-calendar) autostarted and died
# at every login with a symbol lookup error: messagelib wants
# setFormatTypes(const QFlags<...>&) while ktextaddons-qt6 2.0.1 ships it by
# value. The soname stayed .so.1 across that ABI break, so RPM's dependency
# check never caught it — nothing to fix locally, and none of this suite is used
# here (no mail account, calendar, or address book was ever configured).
#
# akonadi-calendar drags the rest of the suite out with it: calendarsupport,
# eventviews, incidenceeditor, kdepim-addons, kdepim-runtime, kmail, kontact,
# korganizer and their -libs. akregator and kaddressbook are NOT in that
# closure, so they're listed explicitly — leaving either behind keeps the whole
# akonadi server stack alive, which defeats the point.
KDEPIM_CRUFT=(
  akonadi-calendar
  akregator
  kaddressbook
)

setup-deplasma() {
  if ! is-fedora; then
    return
  fi

  # Build the removal list from what's actually installed, so re-runs are a
  # cheap no-op and a partially-removed system still converges.
  local targets=()
  local pkg
  for pkg in "${PLASMA_CRUFT[@]}" "${KDEPIM_CRUFT[@]}"; do
    rpm -q "$pkg" &> /dev/null && targets+=("$pkg")
  done

  # plasma-login-manager is the Fedora KDE spin's display manager (there is no
  # sddm on a stock KDE install). Only remove it once sddm has actually taken
  # over, or the machine is left with no graphical login. setup-sddm runs first
  # in run-desktop and does that switch; this guard is the backstop.
  if rpm -q plasma-login-manager &> /dev/null; then
    local active_dm
    active_dm="$(basename "$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null)" 2>/dev/null)"
    if [[ "$active_dm" == "sddm.service" ]]; then
      targets+=(plasma-login-manager)
    else
      warn "Keeping plasma-login-manager: sddm is not the active display manager (found: ${active_dm:-none})."
    fi
  fi

  if [[ ${#targets[@]} -eq 0 ]]; then
    return
  fi

  substep "Removing ${#targets[@]} unused Plasma / KDE PIM packages..."
  sudo dnf remove -y "${targets[@]}" \
    || bootstrap_error "Failed to remove the Plasma / KDE PIM cruft" \
      "Inspect the transaction manually: sudo dnf remove --assumeno ${targets[*]}"

  # With the PIM suite gone, akonadi's database under ~/.local/share/akonadi is
  # orphaned — on this machine ~113MB of an empty MariaDB instance the server
  # creates on first start. Deliberately NOT deleted automatically: telling an
  # empty akonadi from one holding a real local mail store means inspecting the
  # resource data, and no heuristic worth trusting fits in a bootstrap step. A
  # fresh machine never accumulates it, so it isn't reproducible state either.
  # Report it and let the operator decide.
  if [[ -d "$HOME/.local/share/akonadi" ]]; then
    notice "Orphaned akonadi DB left at ~/.local/share/akonadi ($(du -sh "$HOME/.local/share/akonadi" 2> /dev/null | cut -f1))."
    notice "If no mail/calendar was ever configured: rm -rf ~/.local/share/akonadi ~/.config/akonadi"
  fi

  # drkonqi's user units go with the package; drop the mask symlinks used to
  # muzzle the crash loop while it was still installed.
  rm -f "$HOME/.config/systemd/user/drkonqi-coredump-launcher.socket" \
        "$HOME/.config/systemd/user/drkonqi-coredump-pickup.service" \
        "$HOME/.config/systemd/user/drkonqi-coredump-cleanup.timer"

  # Restore the stock coredump handler. Breaking the loop by hand means
  # pointing kernel.core_pattern at /bin/false; with drkonqi gone,
  # systemd-coredump is safe again. sysctl --system re-reads the shipped
  # /usr/lib/sysctl.d/50-coredump.conf.
  sudo sysctl --system &> /dev/null || true
}

# Install fonts and refresh the font cache. Two sources:
#   1. Small TTF/OTFs vendored in etc/fonts (3270, Berkeley Mono, JetBrains
#      Mono, MonoLisa) — copied straight in.
#   2. Iosevka Nerd Font Mono — the primary terminal/editor font
#      (ghostty font-family, neovide guifont). Its v3.x weights are ~13MB
#      each, too big to vendor, so the four core Mono weights are pulled from
#      the pinned Nerd Fonts release and cached. The 374MB zip is only fetched
#      when Iosevka isn't already installed, so re-runs are cheap.
# Everything lands in <font-dir>/Juliet so the repo owns that subtree.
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

# The proprietary nvidia driver, from RPM Fusion nonfree (setup-dnf enables
# it). Installed here rather than from the DNFfile because it only belongs on
# machines with an NVIDIA GPU. akmod-nvidia pulls the whole driver stack
# (xorg-x11-drv-nvidia + -libs, kmodsrc, nvidia-modprobe, nvidia-settings,
# nvidia-persistenced) and rebuilds the kernel module on every kernel bump; the
# -cuda subpackage adds nvidia-smi and the CUDA runtime. mokutil stages the
# Secure Boot key enrollment in setup-nvidia-secureboot.
NVIDIA_PACKAGES=(akmod-nvidia xorg-x11-drv-nvidia-cuda mokutil)

setup-nvidia() {
  if ! is-linux || ! has-nvidia-gpu; then
    return
  fi
  if is-gentoo; then
    setup-nvidia-gentoo
    return
  fi

  local missing=() pkg
  for pkg in "${NVIDIA_PACKAGES[@]}"; do
    rpm -q "$pkg" &> /dev/null || missing+=("$pkg")
  done
  if (( ${#missing[@]} == 0 )); then
    unchanged "nvidia driver installed"
    return
  fi

  substep "Installing the nvidia driver (${missing[*]})..."
  if sudo dnf install -y "${missing[@]}"; then
    notice "akmods builds the nvidia module in the background; reboot once it finishes."
  else
    bootstrap_error "Failed to install the nvidia driver" \
      "Install it manually: sudo dnf install ${NVIDIA_PACKAGES[*]}"
  fi
}

# The RPMFusion nvidia driver is compiled locally by akmods and signed with a
# key this machine generates itself (/etc/pki/akmods/certs/public_key.der). With
# Secure Boot on, the kernel refuses to load a module whose key isn't enrolled in
# the firmware's MOK store — and nothing announces it: nvidia-fallback.service
# quietly loads nouveau instead, so the display works and the breakage hides.
# The cost is real though — CUDA is dead despite the -cuda packages being
# installed, nouveau can't reclock Turing so the dGPU runs slow, and
# nvidia-powerd fails with "Allocate Root client failed". The only visible
# symptom was nvidia-settings failing at login with "NVIDIA driver is not
# loaded".
#
# `mokutil --import` only *stages* the key and sets a one-time password; the
# enrollment itself happens in the firmware's MOK Manager screen on the next
# boot and deliberately cannot be automated — physical presence is the point.
setup-nvidia-secureboot() {
  if ! is-fedora; then
    return
  fi
  if ! rpm -q akmod-nvidia &> /dev/null; then
    return
  fi
  # Secure Boot off means unsigned modules load fine — nothing to enroll.
  if ! mokutil --sb-state 2> /dev/null | grep -q 'SecureBoot enabled'; then
    return
  fi
  # The proprietary module loading at all proves the key is already trusted.
  # Tested via /proc/driver/nvidia rather than lsmod: the in-tree
  # nvidia-wmi-ec-backlight module (present on Dell laptops) loads as
  # "nvidia_wmi_ec_backlight" and would false-match a /^nvidia/ grep, silently
  # skipping enrollment forever. Only the real driver creates this directory.
  if [[ -d /proc/driver/nvidia ]]; then
    skip "nvidia driver loaded (MOK key already enrolled)"
    return
  fi
  # A key staged by an earlier run is still waiting on the reboot; importing
  # again would just overwrite the pending request with a new password.
  if mokutil --list-new 2> /dev/null | grep -q .; then
    warn "An akmods key is already staged. Reboot and complete MOK Manager to finish."
    return
  fi

  local key=/etc/pki/akmods/certs/public_key.der
  if ! sudo test -f "$key"; then
    bootstrap_error "akmods signing key not found at $key" \
      "Rebuild the module first: sudo akmods --force"
    return
  fi

  substep "Enrolling the akmods signing key so Secure Boot will load nvidia..."
  notice "mokutil asks for a one-time password — you re-enter it in MOK Manager on reboot."
  # Interactive (prompts twice for the password), so deliberately not wrapped in
  # spin() — the spinner would hide the prompt and look like a hang.
  if sudo mokutil --import "$key"; then
    warn "Reboot to finish: MOK Manager -> Enroll MOK -> Continue -> Yes -> that password."
  else
    bootstrap_error "Failed to stage the akmods key for MOK enrollment" \
      "Retry manually: sudo mokutil --import $key"
  fi
}

# The nvidia driver ships Runtime D3 disabled — /proc/driver/nvidia/gpus/*/power
# reports "Runtime D3 status: Disabled by default" — so on a laptop the dGPU
# stays powered from boot even when nothing is using it. On an XPS 15 9500, under
# nouveau its GTX 1650 Ti idled in D3cold; the first boot on the proprietary
# driver had it in D0 for the entire session (runtime_suspended_time 0, active
# 555s). That is pure battery drain and heat, so enabling RTD3 is part of switching drivers, not an
# optional extra.
#
# 0x02 is NVIDIA's most aggressive tier: power the GPU down, video memory
# included, once idle. It needs Turing or newer (this is TU117) plus hardware
# support, both confirmed here — "Video Memory Off: Supported" and "S0ix Platform
# Support: Supported". Where unsupported the driver simply won't engage it.
#
# The udev half already ships with the driver (80-nvidia-pm.rules sets
# power/control=auto on bind for PCI class 0x030200), and nvidia is not in the
# initramfs — no nvidia arguments on the kernel cmdline, and the module loads
# after root is mounted — so modprobe.d alone is enough. No dracut regeneration,
# but it does need a reboot to take effect.
setup-nvidia-powermgmt() {
  if ! is-fedora; then
    return
  fi
  if ! rpm -q akmod-nvidia &> /dev/null; then
    return
  fi

  # The modprobe option lives in etc/modprobe/juliet-nvidia-pm.conf.
  substep "Enabling nvidia Runtime D3 so the dGPU powers down when idle..."
  install-system-file "$JULIET_DIR/etc/modprobe/juliet-nvidia-pm.conf" \
    /etc/modprobe.d/juliet-nvidia-pm.conf
  case $? in
    0) notice "nvidia Runtime D3 change takes effect on the next reboot." ;;
    1) unchanged "already enabled" ;;
  esac
}

# A laptop: the kernel lists a battery (BAT0, BAT1, ...) under power_supply.
has-battery() {
  local supply
  for supply in /sys/class/power_supply/BAT*; do
    [[ -e "$supply" ]] && return 0
  done
  return 1
}

# On battery, Fedora's tuned-ppd swaps "balanced" for its balanced-battery
# profile, which only nudges the CPU's energy preference and leaves turbo on.
# This maps it to Juliet's own profile instead: the same energy preference,
# plus turbo off and runtime PM turned on for the PCI devices that default to
# always-on. The trade is speed: on battery the CPU stays at its base clock.
# Choosing "performance" in the power-profile switch brings turbo back, and
# tuned undoes all of it on AC.
#
# The profile is etc/tuned/juliet-battery/tuned.conf; etc/tuned/ppd.conf is
# tuned-ppd's stock mapping with the one battery line changed. Check it with
# `tuned-adm active` while unplugged.
setup-battery-profile() {
  if ! is-fedora; then
    return
  fi
  if ! rpm -q tuned-ppd &> /dev/null; then
    return
  fi

  substep "Installing the juliet-battery tuned profile (no turbo on battery)..."
  local rc changed=0
  # Profile first: tuned-ppd refuses a mapping that names a missing profile.
  install-system-file "$JULIET_DIR/etc/tuned/juliet-battery/tuned.conf" \
    /etc/tuned/profiles/juliet-battery/tuned.conf
  rc=$?
  (( rc == 2 )) && return
  (( rc == 0 )) && changed=1

  install-system-file "$JULIET_DIR/etc/tuned/ppd.conf" /etc/tuned/ppd.conf
  rc=$?
  (( rc == 2 )) && return
  (( rc == 0 )) && changed=1

  if (( ! changed )); then
    unchanged "profile and battery mapping current"
    return
  fi

  sudo systemctl restart tuned tuned-ppd \
    || bootstrap_error "Failed to restart tuned" \
      "Restart it manually: sudo systemctl restart tuned tuned-ppd"
}

# Sleep stays on s2idle, on purpose. The XPS 15 9500's firmware also lists S3
# ("deep" in /sys/power/mem_sleep), which would draw less asleep, but the
# machine never came back from it: a trial on 2026-11-27 (kernel 7.2.13,
# nvidia 615.78) logged "PM: suspend entry (deep)" and nothing after, and
# needed a hard power-off. Don't set mem_sleep_default=deep here.
# bin/sleep-drain-log (journalctl -t sleep-drain) records what each s2idle
# sleep costs.

setup-sddm-applicable() { is-linux && command -v sddm &> /dev/null; }

setup-deplasma-applicable() { is-fedora; }

setup-nvidia-applicable() { is-linux && has-nvidia-gpu; }

setup-nvidia-kms-applicable() { is-gentoo && has-nvidia-gpu; }

setup-desktop-services-applicable() { is-gentoo; }

setup-hyprlock-pam-applicable() { is-gentoo && command -v hyprlock &> /dev/null; }

setup-nvidia-secureboot-applicable() { is-fedora && has-nvidia-gpu; }

setup-nvidia-powermgmt-applicable() { is-fedora && has-nvidia-gpu; }

setup-battery-profile-applicable() {
  is-fedora && has-battery && rpm -q tuned-ppd &> /dev/null
}

setup-keyd-applicable() { is-linux && command -v keyd &> /dev/null; }

setup-fingerprint-applicable() { is-fedora && has-goodix-533c; }

# =============================================================================
# Gentoo
# =============================================================================

# The nvidia driver from ::gentoo, built against the running dist-kernel. With
# USE=dist-kernel the package depends on the kernel's exact subslot, so every
# gentoo-kernel-bin upgrade rebuilds it in the same emerge — the Gentoo
# counterpart of akmods. Secure Boot (setup-nvidia-secureboot) is Fedora's
# akmods-key problem and doesn't apply. The driver's device nodes are created
# group video (NVreg_DeviceFileGID in its modprobe.d file), so the desktop user
# needs that group or CUDA/NVENC fail with permission errors.
setup-nvidia-gentoo() {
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
# one place that wins over any modprobe.d file, so state them anyway. Fedora's
# akmod-nvidia adds these itself (via grubby); Gentoo's GRUB reads them from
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

# Gentoo enables nothing on install, and its packages don't apply systemd
# presets: NetworkManager and bluetoothd stay off, and PipeWire's user units
# have to be enabled per user (its ebuild says as much). Fedora gets all of this
# from presets. sddm is enabled by setup-sddm. power-profiles-daemon backs
# noctalia's power_profile widget (tuned-ppd's job on Fedora).
GENTOO_SYSTEM_SERVICES=(NetworkManager.service bluetooth.service power-profiles-daemon.service)
# wireplumber.service needs --force: it claims an alias another session manager
# may already hold (pipewire's elog prescribes exactly this).
GENTOO_USER_UNITS=(pipewire.socket pipewire-pulse.socket wireplumber.service)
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
    bootstrap_error "No systemd user session, so PipeWire's user units weren't enabled" \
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
# supply Gentoo's equivalent only when it's missing (Fedora's comes with the
# package, and setup-fingerprint manages it there).
setup-hyprlock-pam() {
  is-gentoo || return 0
  substep "Checking hyprlock's PAM file..."
  if [[ -f /etc/pam.d/hyprlock ]]; then
    unchanged "present"
    return
  fi
  install-system-file "$JULIET_DIR/etc/pam/hyprlock-gentoo" /etc/pam.d/hyprlock
}
