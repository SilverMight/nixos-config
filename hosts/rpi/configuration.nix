{ config, pkgs, inputs, ... }:

{
  imports =
    [ 
      ./hardware-configuration.nix
      ../../common/default.nix
    ];

  # ==========================================
  # 1. BOOT & SYSTEM
  # ==========================================
  # extlinux for PI
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = true;

  boot.kernel.sysctl = {
    # need to do this for the build to not fail:
    # https://github.com/nixos/nixpkgs/issues/513512
    "vm.mmap_rnd_bits" = 24;

    # Immich: redis/valkey needs overcommit for background saves
    "vm.overcommit_memory" = 1;
  }; 

  # Basic Networking
  networking.hostName = "rpi"; 
  networking.networkmanager.enable = true;

  # ==========================================
  # USER & ACCESS (Specifics only)
  # ==========================================
  users.users.silvermight = {
    extraGroups = [ "networkmanager" "wheel" "docker" ];
    # Hermes container's key (/opt/data/.ssh on the pi), so Rei can ssh the
    # host directly: WoL from the LAN interface + local nixos-rebuild.
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEJ1pg7tYXU5w0bjSnoQmZONtbVZVbpIYSy+L8L/6WGL hermes-pi@rpi"
    ];
  };

  # no sudo passwd
  security.sudo.wheelNeedsPassword = false;
  security.sudo.extraRules = [
    {
      users = ["silvermight"];
      commands = [
        {
          command = "ALL";
          options = ["NOPASSWD"];
        }
      ];
    }
  ];

  ## PACKAGES (Specific to RPi)
  environment.systemPackages = with pkgs; [
    vim
    htop
    btop
    git
    curl
    tree
    libraspberrypi
    nfs-utils
    cryptsetup
    btrfs-progs
    smartmontools
    tmux
    duperemove
  ];

  networking.firewall = {
    enable = true;
    allowedTCPPorts = [ 22 2049 2283 ]; # SSH & NFS
    allowedUDPPorts = [ 2049 ];    # NFS
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = false;
    };
  };

  # ==========================================
  # ARGON ONE M.2 CASE (fan + power button)
  # ==========================================
  # nixpkgs module (pkgs.argononed) handles the dtbo overlay + systemd service.
  services.hardware.argonone.enable = true;

  # Module has no fan-curve options; pass them via argononed.conf.
  environment.etc."argononed.conf".text = ''
    temps=55,60,65
    fans=25,50,100
    hysteresis=4
    loglevel=4
  '';

  # ==========================================
  # FILESYSTEMS
  # ==========================================

  # These are on an external drive that I don't want automounted, must cryptsetup when needed; 
  # this just helps mount points be available for NFS, and options
  fileSystems."/mnt/backup" = {
    device = "/dev/mapper/backup";
    fsType = "btrfs"; 
    options = [ "noauto" "nofail" "noatime" "compress=zstd" ];
  }; 

  fileSystems."/mnt/meme" = {
    device = "/dev/mapper/meme"; 
    fsType = "btrfs"; 
    options = [ "noauto" "nofail" "user" "noatime" "compress=zstd" ];
  };

  # WD Elements 25A3 rejects WRITE SAME(16) discards and needs UNMAP
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="scsi_disk", ATTRS{idVendor}=="1058", ATTRS{idProduct}=="25a3", ATTR{provisioning_mode}="unmap"
  '';

  # ==========================================
  #  SERVICES
  # ==========================================
  services.nfs.server.enable = true;
  services.nfs.server.exports = ''
    /mnt/backup joey-archlinuxpc.lan(rw,nohide,insecure,no_subtree_check,no_root_squash,crossmnt)
    /mnt/meme  joey-archlinuxpc.lan(rw,async,all_squash,anonuid=1001,anongid=100,no_subtree_check)
  '';

  # Smartmondaemon 
  services.smartd = {
    enable = true;
    autodetect = true; 
    defaults.autodetected = "-a -o on -S on -n standby,q -s (S/../.././02|L/../../7/04)";
    notifications.wall.enable = true;
  };

  # Borg hosting
  services.borgbackup.repos = {
    borgRepo = {
      path = "/mnt/backup/borg";
      authorizedKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICVISoOZI3rWLfDH6wTADb4Q1G2i3vKukozEkRwa2oD3 borg-backup-key"
      ];
    };

    archRoot = {
      path = "/mnt/backup/borg-root";
      authorizedKeys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA/gHwdQF9cpfYiwakVXM3OauhCS7J9/HYl1/m+sJbRl root@joey-archlinuxpc"
      ];
    };
  };

  virtualisation.docker.enable = true;

  # ==========================================
  # SECRETS
  # ==========================================
  # IONOS API key for ACME DNS-01 lives in a root-only file on the host:
  #   /etc/caddy.env  ->  IONOS_API_KEY=<prefix>.<secret>
  # (hand-managed; sops-nix for the rpi is deferred — its Go helper wasn't in
  # the aarch64 binary cache and took ~15min to build. hosts/rpi/secrets.yaml
  # + .sops.yaml recipient are already set up for when it's switched back.)
  # ==========================================
  # INTERNAL HTTPS — ACME (IONOS DNS-01) + Caddy
  # ==========================================
  # Wildcard *.rpi.silvermight.com resolves to 192.168.1.127 in public DNS
  # (RFC1918 A record, nothing port-forwarded). lego gets the wildcard cert
  # via DNS-01 so no inbound 80/443 from the internet is needed. Services
  # stay LAN-only. Using stock caddy (no plugin build); acme reloads caddy
  # on renewal.
  security.acme = {
    acceptTerms = true;
    defaults.email = "silver@silvermight.com";
  };

  security.acme.certs."rpi.silvermight.com" = {
    domain = "rpi.silvermight.com";
    extraDomainNames = [ "*.rpi.silvermight.com" ];
    dnsProvider = "ionos";
    environmentFile = "/etc/caddy.env";
    group = "caddy";
    reloadServices = [ "caddy.service" ];
  };

  services.caddy = {
    enable = true;
    openFirewall = true;
    virtualHosts."hermes.rpi.silvermight.com" = {
      useACMEHost = "rpi.silvermight.com";
      extraConfig = ''
        reverse_proxy 127.0.0.1:9120
      '';
    };
    virtualHosts."degoog.rpi.silvermight.com" = {
      useACMEHost = "rpi.silvermight.com";
      extraConfig = ''
        reverse_proxy 192.168.1.127:4444
      '';
    };
    virtualHosts."vault.rpi.silvermight.com" = {
      useACMEHost = "rpi.silvermight.com";
      extraConfig = ''
        reverse_proxy 127.0.0.1:8222
      '';
    };
  };

  # ==========================================
  # VAULTWARDEN (Bitwarden-compatible, LAN only)
  # ==========================================
  services.vaultwarden = {
    enable = true;
    # sqlite_system is the module/package default
    dbBackend = "sqlite_system";
    domain = "vault.rpi.silvermight.com";
    backupDir = "/var/backup/vaultwarden"; # daily sqlite .backup via module timer
    config = {
      ROCKET_ADDRESS = "127.0.0.1";
      ROCKET_PORT = 8222;
      ROCKET_LOG = "critical";
      SIGNUPS_ALLOWED = false;  # account exists (2026-12-24); invites via admin only
      SIGNUPS_VERIFY = true;
      INVITATIONS_ALLOWED = true;
      SHOW_PASSWORD_HINT = false;
      WEB_VAULT_ENABLED = true;
      SENDS_ALLOWED = false;
    };
  };

  # Syncthing: shares the ~/Sync root (folder "default") with the Hermes
  # container's volume. The folder lives under the host path that docker
  # bind-mounts as /opt/data (~/hermes/data), the one path the Hermes
  # container can read and write; /opt/data/obsidian-vault is a symlink to
  # ~/Sync/Obsidian inside the volume.
  services.syncthing = {
    enable = true;
    openDefaultPorts = true; # 22000/tcp+udp, 21027/udp: the rpi firewall was blocking sync
    # silvermight is UID 1001, same as the container's hermes user..
    user = "silvermight";
    group = "users";
    dataDir = "/home/silvermight/hermes/data/syncthing";
    configDir = "/home/silvermight/hermes/data/syncthing/config";
    # config is owned by the module (overrideDevices/overrideFolders default
    # to true), so the peer has to be declared here or it gets wiped on restart
    settings.devices.joey-archlinuxpc = {
      id = "YBC4YYY-MHV3XRF-DXT6DAK-CUSMWCZ-DRG4XYB-IPOBQ23-DBQ7HN5-YCVATQZ";
      addresses = [ "dynamic" ];
    };
    settings.devices.SM-S916U1 = {
      id = "Q3W5Z4C-5ET5AFM-Z5TH75P-VHNKFMW-LHYQHC2-RUQKOJC-TPXPFQQ-6N6SLQF";
      addresses = [ "dynamic" ];
    };
    settings.folders."default" = {
      path = "/home/silvermight/hermes/data/Sync";
      devices = [ "joey-archlinuxpc" "SM-S916U1" ];
      type = "sendreceive";
      rescanIntervalS = 3600;
      fsWatcherEnabled = true;
    };
  };

  # ==========================================
  # BORG BACKUP (pi -> /mnt/backup/borg-pi)
  # ==========================================
  # Passphrase: root 600 /var/lib/borgmatic/passphrase (no trailing newline).
  # One-time init: borg init --encryption repokey-blake2 /mnt/backup/borg-pi
  # Timer: daily 00:00 (after vaultwarden's 23:00 dump).
  services.borgmatic = {
    enable = true;
    configurations.rpi = {
      source_directories = [
        "/home/silvermight"
        "/var/lib/vaultwarden"
        "/var/backup/vaultwarden"
        "/var/lib/caddy"
        "/var/lib/acme"
        "/etc/caddy.env"
        "/etc/ssh"
        "/mnt/backup/immich-app"
      ];
      repositories = [
        {
          path = "/mnt/backup/borg-pi";
          label = "local";
        }
      ];
      encryption_passcommand = "cat /var/lib/borgmatic/passphrase";
      archive_name_format = "rpi-{now}";
      keep_daily = 7;
      keep_weekly = 4;
      keep_monthly = 6;
      checks = [ "repository" ];
      sqlite_databases = [
        {
          name = "vaultwarden";
          path = "/var/lib/vaultwarden/db.sqlite3";
        }
      ];
      exclude_caches = true;
    };
  };

  # ==========================================
  # MEMORY MANAGEMENT
  # ==========================================
  zramSwap = {
    enable = true;
    memoryPercent = 100;
  };

  services.earlyoom = {
    enable = true;
    freeMemThreshold = 5;
    freeSwapThreshold = 5;
    enableNotifications = true;
  };

  # Conflict w/ earlyoom and smartd...
  services.systembus-notify.enable = true;


  # ==========================================
  # MAINTENANCE
  # ==========================================
  services.fstrim.enable = true;

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  system.stateVersion = "25.11"; 
}
