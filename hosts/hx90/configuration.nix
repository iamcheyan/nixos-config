{ config, lib, pkgs, localRoot ? "", ... }:

let
  localHost = if localRoot != "" then "${localRoot}/hosts/hx90.nix" else null;
in
{
  imports = [
    ./hardware-configuration.nix
    ../../mir2ei.nix
    ../../modules/workstation.nix
    ../../modules/update-snapshots.nix
    ../../inux.nix
    ./apps.nix
    ../../modules/devenv.nix
    ../../modules/deploy.nix
    ../../modules/inua-windows-vm.nix
  ] ++ lib.optional (localHost != null && builtins.pathExists localHost) localHost;

  fileSystems."/storage" = {
    device = "/dev/disk/by-uuid/fafd663a-4c19-42ba-bea3-a7ead53d7dfd";
    fsType = "ext4";
    options = [ "nofail" ];
  };

  # The 512 GB Kodak SSD is a general VM store: plain ext4 labeled VMSTORE,
  # holding per-VM disk images. Nothing on this host passes a block device
  # through to a guest, so the whole disk stays usable by many VMs.
  #
  # gvfs/udisks hide a system volume that is mounted outside /media,
  # /run/media and /mnt, and hide anything mounted under /mnt too unless
  # x-gvfs-show is set. Both rules are overridden here so the desktop and
  # Inua's files app list the drive like any other.
  fileSystems."/mnt/VMSTORE" = {
    device = "/dev/disk/by-label/VMSTORE";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=10" "x-gvfs-show" ];
  };

  # Keep the VM store mounted. /mnt/VMSTORE is in fstab, so systemd mounts it
  # at boot; this denies the udisks paths that would take it away again
  # (unmount, eject, power-off) for every non-root subject, keyed on the
  # drive's serial rather than a /dev node that can move. Root keeps access so
  # recovery and maintenance still work.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (subject.user == "root") {
        return;
      }
      var blocked = [
        "org.freedesktop.udisks2.filesystem-unmount-others",
        "org.freedesktop.udisks2.filesystem-fstab",
        "org.freedesktop.udisks2.eject-media",
        "org.freedesktop.udisks2.eject-media-system",
        "org.freedesktop.udisks2.eject-media-other-seat",
        "org.freedesktop.udisks2.power-off-drive",
        "org.freedesktop.udisks2.power-off-drive-system",
        "org.freedesktop.udisks2.power-off-drive-other-seat"
      ];
      if (blocked.indexOf(action.id) == -1) {
        return;
      }
      if (action.lookup("drive.serial") == "E503GH38400867") {
        return polkit.Result.NO;
      }
    });
  '';

  # Windows VM support for the Inua session (HX90 test host): Docker for the
  # Dockur container, FreeRDP to connect, and the QEMU utilities the doctor
  # uses. tetsuya gets Docker socket access, which is root-equivalent; remove
  # this before distributing the machine's configuration.
  services.inuaWindowsVm = {
    enable = true;
    dockerUsers = [ "tetsuya" ];
  };

  networking.hostName = "hx90";

  # Run 30-day Nix GC once in the background on every boot.
  nix.gc.automatic = false;

  systemd.services.nix-gc-on-boot = {
    description = "Nix garbage collection at boot";
    wantedBy = [ "multi-user.target" ];
    after = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${config.nix.package}/bin/nix-collect-garbage --delete-older-than 30d";
    };
  };

  # Tailscale mesh VPN; authentication is performed after activation.
  services.tailscale = {
    enable = true;
    # Keep the daemon's Tailscale SSH server preference enabled on activation.
    extraSetFlags = [ "--ssh" ];
  };
  services.flatpak.enable = true;
  services.syncthing = {
    enable = true;
    user = "tetsuya";
    group = "users";
    dataDir = "/home/tetsuya";
    configDir = "/home/tetsuya/.local/state/syncthing";
    openDefaultPorts = false;
    settings = {
      devices.debian = {
        id = "A43UXGE-Q2NW3JR-AWKZZNG-LAKZGYW-VGBLPA2-TYB6MIA-S5WHR75-VSKTKAK";
        addresses = [ "tcp://192.168.3.82:22000" ];
      };
      folders = {
        "mir2ei-client" = {
          id = "mir2ei-client";
          label = "Mir2EI client — Debian source";
          path = "/home/tetsuya/mir2ei";
          type = "receiveonly";
          devices = [ "debian" ];
        };
        "mir2ei-webdata" = {
          id = "mir2ei-webdata";
          label = "Mir2EI WebData — Debian source";
          path = "/home/tetsuya/mir2ei-webdata";
          type = "receiveonly";
          devices = [ "debian" ];
        };
      };
      options.listenAddresses = [ "tcp://0.0.0.0:22000" ];
    };
  };
  environment.sessionVariables.XDG_DATA_DIRS = [
    "/home/tetsuya/.local/share/flatpak/exports/share"
    "/var/lib/flatpak/exports/share"
  ];

  # Inua is HX90's normal desktop session: SDDM preselects it, so logging in
  # from the greeter starts the shell rather than Labwc. Other hosts keep
  # modules/desktop.nix's default.
  services.displayManager.defaultSession = lib.mkForce "inua";
  services.displayManager.sessionPackages = [ pkgs.wayfire ];
  programs.labwcPreview.enable = true;

  # Virtual machines on the VMSTORE SSD, managed from virt-manager. libvirtd
  # is a system unit, so a guest keeps running whatever the desktop session
  # does. Disk images belong on /mnt/VMSTORE, not the btrfs root pool.
  virtualisation.libvirtd = {
    enable = true;
    onBoot = "ignore";
    onShutdown = "shutdown";
    qemu.runAsRoot = true;
    # Windows 11 requires a TPM 2.0; guests get an emulated one from swtpm.
    qemu.swtpm.enable = true;
  };
  programs.virt-manager.enable = true;
  # libvirtd pulls in cloud-hypervisor 53.1, which nixpkgs 26.05 marks
  # insecure (GHSA-v7p5-939x-236r) without shipping the fixed 54.2 on this
  # branch. Permit it temporarily so CI evaluation passes; guests here are
  # trusted. Remove once the branch ships a fixed cloud-hypervisor.
  nixpkgs.config.permittedInsecurePackages = [ "cloud-hypervisor-53.1" ];
  users.users.tetsuya.extraGroups = [ "libvirtd" ];

  # Keep the Hermes remote API peer available when the user is logged out.
  users.users.tetsuya.linger = true;

  environment.systemPackages = with pkgs; [
    curl
    ffmpeg
    git
    google-chrome
    microsoft-edge
    vscode
    nodejs_24
    (pkgs.callPackage ../../modules/packages/ai-usagebar.nix { })
    (pkgs.callPackage ../../modules/packages/cindy.nix { })
    bitwarden-desktop
    bitwarden-cli
    ripgrep
    # Compiles ui/*.blp into the committed ui/*.ui (inua's `make generate`).
    blueprint-compiler
    tigervnc
    xz
    (pkgs.callPackage ../../modules/packages/orca.nix { })
    # QEMU backend for inua-vm: core emulator, UEFI firmware, SPICE viewer
    # and the OS-info database that lists downloadable install media.
    qemu_kvm
    OVMF
    virt-viewer
    osinfo-db
    osinfo-db-tools
  ];


  # Install Furigana Maker from the Chrome Web Store for every Chrome profile.
  environment.etc."opt/chrome/policies/managed/furigana-maker.json".text = builtins.toJSON {
    ExtensionSettings.heodojceeinbkfjfilnfminlkgbacpfp = {
      installation_mode = "force_installed";
      update_url = "https://clients2.google.com/service/update2/crx";
    };
  };

  # Keep the Intel AX200 awake. HX90 is an always-on remote host and the
  # extender occasionally loses beacons while the adapter is in its default
  # power-saving mode; that can leave NetworkManager with IPv6 but no IPv4.
  boot.extraModprobeConfig = ''
    options iwlwifi power_scheme=1
  '';

  # Recover the common partial-reconnect state without restarting Cindy or
  # NetworkManager globally: Wi-Fi is associated, but IPv4/DHCP disappeared.
  systemd.services.hx90-wifi-ipv4-recovery = {
    description = "Recover missing IPv4 lease on HX90 Wi-Fi";
    wantedBy = [ "multi-user.target" ];
    after = [ "NetworkManager.service" ];
    wants = [ "NetworkManager.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "hx90-wifi-ipv4-recovery" ''
        set -eu
        iface=wlp3s0
        connection=C40FA623BF09-5G
        if ${pkgs.networkmanager}/bin/nmcli -t -f GENERAL.STATE device show "$iface" | grep -q '^GENERAL.STATE:100'; then
          if ! ${pkgs.iproute2}/bin/ip -4 route show default dev "$iface" | grep -q '^default'; then
            ${pkgs.networkmanager}/bin/nmcli connection up "$connection"
          fi
        fi
      '';
    };
  };

  systemd.timers.hx90-wifi-ipv4-recovery = {
    description = "Periodically check HX90 Wi-Fi IPv4 lease";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "1min";
      Unit = "hx90-wifi-ipv4-recovery.service";
    };
  };

  # The peer is bound to this host's LAN address; only the local subnet may
  # connect to TCP/8377 and the Syncthing data port.
  networking.firewall.extraCommands = ''
    iptables -w -A nixos-fw -s 192.168.3.0/24 -p tcp --dport 8377 -j nixos-fw-accept
    iptables -w -A nixos-fw -s 192.168.3.0/24 -p tcp --dport 22000 -j nixos-fw-accept
  '';
  networking.firewall.extraStopCommands = ''
    iptables -w -D nixos-fw -s 192.168.3.0/24 -p tcp --dport 8377 -j nixos-fw-accept 2>/dev/null || true
    iptables -w -D nixos-fw -s 192.168.3.0/24 -p tcp --dport 22000 -j nixos-fw-accept 2>/dev/null || true
  '';

  # Flux negotiates its TCP listener on one port in this range and uses UDP
  # 1716 for discovery. Permit those connections from the home LAN and the
  # Tailscale interface only; do not expose the phone-link service on every
  # network interface.
  networking.firewall.interfaces."wlp3s0" = {
    allowedTCPPortRanges = [ { from = 1716; to = 1764; } ];
    allowedUDPPorts = [ 1716 ];
  };
  networking.firewall.interfaces."tailscale0" = {
    allowedTCPPortRanges = [ { from = 1716; to = 1764; } ];
    allowedUDPPorts = [ 1716 ];
  };
  systemd.tmpfiles.rules = [ "d /home/tetsuya/mir2ei-webdata 0750 tetsuya users -" ];

  home-manager.users.tetsuya = { ... }: {
    xdg.desktopEntries.code = {
      name = "Visual Studio Code";
      genericName = "Text Editor";
      comment = "Code Editing. Redefined.";
      exec = "${pkgs.vscode}/bin/code --ozone-platform=wayland %F";
      icon = "vscode";
      terminal = false;
      categories = [ "Utility" "TextEditor" "Development" "IDE" ];
      mimeType = [ "text/plain" ];
      settings = {
        StartupWMClass = "Code";
        StartupNotify = "true";
      };
    };
  };

  # Disk hibernation: this host has a 68.4 GiB NVMe swap partition (UUID from
  # hardware-configuration.nix) and ~62 GiB RAM. NixOS does not wire resume=
  # from swapDevices alone.
  boot.resumeDevice = "/dev/disk/by-uuid/cfceef33-5044-4a72-8c01-c8d1f4444f00";

  # Prevent applications (such as Bitwarden / Electron memfd_secret) from disabling
  # disk hibernation dynamically via the kernel's secretmem_active() check.
  boot.kernelParams = [ "secretmem.enable=0" ];

  # Keep lid/power-button suspend. Do not auto-sleep on idle.
  services.logind.settings.Login = {
    IdleAction = "ignore";
    HandleLidSwitch = "suspend";
    HandlePowerKey = "suspend";
    HandleSuspendKey = "suspend";
  };

  # Low-latency remote desktop/game streaming for macOS Moonlight clients.
  # Auto-login is intentional: this is a privately owned workstation and the
  # remote desktop must have a graphical session available after boot.
  services.sunshine = {
    enable = true;
    autoStart = true;
    openFirewall = true;
    capSysAdmin = true;
  };
  services.displayManager.autoLogin = {
    enable = false;
    user = "tetsuya";
  };

  # Keep suspend modes disabled while this workstation is being used remotely,
  # but allow an explicit disk hibernation from the local power menu.
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "yes";
    AllowHybridSleep = "no";
    AllowSuspendThenHibernate = "no";
    # ACPI S4 poweroff fails on this firmware: xhci 0000:04:00.4 returns EBUSY
    # (-16), USB resets count as a wakeup, and the kernel rolls the image back.
    # After the snapshot is on disk, do a normal poweroff instead of S4.
    HibernateMode = "shutdown";
  };

  # zram pages live in RAM. Flush them to the NVMe resume swap before the
  # hibernation snapshot. systemd-sleep's PATH has no awk, so parse meminfo
  # in pure shell and use store paths for swapoff/systemctl.
  environment.etc."systemd/system-sleep/10-hibernate-zram.sh" = {
    mode = "0755";
    text = ''
      #!/bin/sh
      # systemd-sleep calls hooks as: <script> pre|post suspend|hibernate
      [ "$2" = "hibernate" ] || exit 0
      case "$1" in
        pre)
          echo 0 > /sys/power/image_size 2>/dev/null || true
          for f in /sys/bus/usb/devices/*/power/wakeup /sys/bus/pci/devices/*/power/wakeup; do
            echo disabled > "$f" 2>/dev/null || true
          done
          ${pkgs.util-linux}/bin/swapoff /dev/zram0 || true
          ;;
        post)
          mem_kb=0
          while read -r key val _; do
            if [ "$key" = "MemTotal:" ]; then
              mem_kb=$val
              break
            fi
          done < /proc/meminfo
          if [ -n "$mem_kb" ] && [ "$mem_kb" -gt 0 ]; then
            echo $(( mem_kb * 1024 * 2 / 5 )) > /sys/power/image_size 2>/dev/null || true
          fi
          echo 1 > /sys/block/zram0/reset 2>/dev/null || true
          ${pkgs.systemd}/bin/systemctl restart systemd-zram-setup@zram0.service || true
          ;;
      esac
    '';
  };

  system.stateVersion = "26.05";
}
