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
  # MEMORY MANAGEMENT
  # ==========================================
  zramSwap = {
    enable = true;
    memoryPercent = 50;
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
