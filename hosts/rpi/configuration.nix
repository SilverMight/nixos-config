{ config, pkgs, inputs, ... }:

let
  # SearXNG with our own branding (ReiNX logo). searxng reads its templates and
  # static assets from the package tree, so copy those and swap the logo files
  # + let the header wordmark keep its aspect ratio (stock CSS forces 30x30).
  searxngBranded = pkgs.runCommand "searxng-branded" { } ''
    mkdir -p $out
    site=$(echo ${pkgs.searxng}/lib/python*/site-packages/searx)
    cp -r $site/templates $out/templates
    cp -r $site/static $out/static
    chmod -R u+w $out
    cp ${./searxng/wordmark.svg} $out/templates/simple/searxng-wordmark.min.svg
    cp ${./searxng/wordmark.svg} $out/static/themes/simple/img/wordmark.svg
    # home page: stock is an <h1>SearXNG</h1> text, swap in the logo lockup
    cat > $out/templates/simple/index.html <<'TPL'
{% extends "simple/base.html" %}
{% block content %}
<div class="index">
    <div class="title">
        <img src="{{ url_for('static', filename='themes/simple/img/wordmark.svg') }}" alt="ReiNX" style="height:clamp(48px, 16vw, 104px);width:auto;max-width:90vw">
    </div>
    {% include 'simple/simple_search.html' %}
{% endblock %}
TPL
    # header: square avatar icon instead of the 30px glyph
    sed -i "s|{% include 'simple/searxng-wordmark.min.svg' without context %}|<img src=\"{{ url_for('static', filename='themes/simple/img/favicon.svg') }}\" alt=\"\" style=\"width:30px;height:30px\">|" $out/templates/simple/search.html
    cp ${./searxng/favicon.svg} $out/static/themes/simple/img/favicon.svg
    cp ${./searxng/favicon.png} $out/static/themes/simple/img/favicon.png
    cp ${./searxng/icon-192.png} $out/static/themes/simple/img/192.png
    cp ${./searxng/icon-512.png} $out/static/themes/simple/img/512.png
    cp ${./searxng/logo.png} $out/static/themes/simple/img/searxng.png
  '';
in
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

  # Syncthing runs as this user so it can read/write the Hermes data dir
  # (the ~/hermes/data dir bind-mounted at /opt/data in the container),
  # owned by UID 1001 / GID 100 with mode 0700. Same UID on the host as
  # inside the container => no chmod / shared-group loosening of the
  # private Hermes data dir needed.
  users.users.hermes = {
    isSystemUser = true;
    uid = 1001;
    group = "users";
    home = "/home/silvermight/hermes/data";
    shell = pkgs.bash;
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

  # SearXNG — self-hosted metasearch backing the Hermes container's web_search
  # (SEARXNG_URL -> http://192.168.1.127:8888, web.search_backend: searxng).
  # JSON output must be enabled explicitly; the stock settings.yml ships html only.
  # Engine list is trimmed to a few reliable ones so one flaky engine can't
  # stall a search on the pi's slow link.
  services.searx = {
    enable = true;
    openFirewall = true;
    settings = {
      # Only engines that actually answer from this home IP are kept: google
      # 403s, duckduckgo/qwant captcha, yahoo errors, startpage/mojeek are
      # 'inactive' in this searxng build (PoW captcha, dropped entirely).
      # brave is on by default; bing and yandex ship disabled -> flip them on.
      use_default_settings.engines.keep_only = [
        "brave" "bing" "yandex" "wikipedia" "google cse"
        # extra general engines to spread the load (all ship disabled)
        "yep" "fireball" "crowdview" "mwmbl" "seznam" "sogou" "baidu" "quark" "naver" "wolframalpha"
        # knowledge-panel style infobox
        "wikidata"
        # image / video / news tabs
        "bing images" "bing news" "bing videos"
        "brave.images" "brave.videos" "brave.news"
      ];
      engines = [
        { name = "bing"; disabled = false; }
        { name = "yandex"; disabled = false; }
        { name = "yep"; disabled = false; }
        { name = "fireball"; disabled = false; }
        { name = "crowdview"; disabled = false; }
        { name = "mwmbl"; disabled = false; }
        { name = "seznam"; disabled = false; }
        { name = "sogou"; disabled = false; }
        { name = "baidu"; disabled = false; }
        { name = "quark"; disabled = false; }
        { name = "naver"; disabled = false; }
        { name = "wolframalpha"; disabled = false; }
      ];
      general.instance_name = "ReiNX";
      server = {
        port = 8888;
        bind_address = "0.0.0.0";
        secret_key = "e8f014a8912ca993a098f700e951190f32536f4e5d846cbabee6728fab7f749b"; # LAN-only instance; key generated for this host
      };
      search = {
        formats = [ "html" "json" ];
        # site icons in the result cards; google's suggestion API for type-ahead
        # (the default duckduckgo both 500s from this IP)
        favicon_resolver = "duckduckgo";
        autocomplete = "google";
      };
      ui = {
        templates_path = "${searxngBranded}/templates";
        static_path = "${searxngBranded}/static";
        # black page bg so the logo's black backdrop blends in
        theme_args.simple_style = "black";
      };
      # PWA icon/splash colors, matching the logo (purple on black)
      brand.pwa_colors = {
        theme_color_light = "#8c2cd6";
        background_color_light = "#000000";
        theme_color_dark = "#8c2cd6";
        background_color_dark = "#000000";
        theme_color_black = "#8c2cd6";
        background_color_black = "#000000";
      };
      outgoing.request_timeout = 3.0;
    };
  };
  # keep the pi's ~1.6G free RAM safe from a runaway searx worker
  systemd.services.searx.serviceConfig.MemoryMax = "500M";

  virtualisation.docker.enable = true;

  # Syncthing: shares the Obsidian vault with the Hermes container's volume.
  # The folder lives under the host path that docker bind-mounts as /opt/data
  # (~/hermes/data), the one path the Hermes container can read and write.
  services.syncthing = {
    enable = true;
    openDefaultPorts = true; # 22000/tcp+udp, 21027/udp: the rpi firewall was blocking sync
    user = "hermes";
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
    settings.folders."obsidian-vault" = {
      path = "/home/silvermight/hermes/data/obsidian-vault";
      devices = [ "joey-archlinuxpc" "SM-S916U1" ];
      type = "sendreceive";
      rescanIntervalS = 3600;
      fsWatcherEnabled = true;
    };
  };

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
