{ config, lib, pkgs, ... }:
let
  # 显示器配置: 合成器、greeter 缩放等共享此来源.
  monitors = config.vix.display.monitors;

  # 为 SDDM greeter 推导缩放 — 取内置屏幕 (eDP) 的缩放值.
  primary = builtins.head (builtins.filter (m: lib.hasPrefix "eDP" m.output) monitors);
  sddmScale =
    if primary != null then primary.scale
    else if monitors != [] then (builtins.head monitors).scale
    else 1.0;
in
{
  system.stateVersion = "26.05";

  # ── 显示器 (单点配置) ────────────────────────────────
  vix.display.monitors = [
    { output = "DP-1";  mode = "1920x1080"; position = "-1280x180"; scale = 1.5; }
    { output = "eDP-1"; mode = "2560x1440"; position = "0x0";       scale = 1.6; }
    { output = "DP-4";  mode = "1920x1080"; position = "1600x180";  scale = 1.5; }
  ];
  vix.display.xwaylandScale = 1.25;

  # ── NixOS 层套件 ───────────────────────────────────
  vix.system.user = {
    hashedPassword = "$6$d9Gm9yC5JN1CNHBQ$EXJWlW33OT8c/64ywgFHoepsmZf9M4KejwlIFdxN.6taFOHLLYWY8Z6a0tSJQ6xAFLxlzgG9LPZqZPGKfUic71";
    extraGroups = [ "wheel" "networkmanager" "video" "render" "audio" "docker" "wireshark" "libvirtd" "mihomo" "plugdev"];
  };
  vix.system.network.proxy.enable = true;
  vix.suites.common.enable = true;
  vix.suites.hyprland.enable = true;
  vix.suites.kde.enable = true;
  vix.suites.apps-light.enable = true;
  vix.suites.apps-heavy.enable = true;
  vix.suites.theme-catppuccin.enable = true;
  vix.suites.gaming.enable = true;
  vix.suites.connection.enable = true;

  # 设备 Profile
  vix.profiles.virtualization.enable = true;
  vix.profiles.nvidia.enable = true;

  users.users.vix_hentx.openssh.authorizedKeys.keys = config.vix.keys.desktopKeys;
  services.udev.packages = [ pkgs.openocd ];
  users.groups.plugdev = {};

  # ── Home Manager ────────────────────────────────────
  home-manager.useGlobalPkgs = true;
  home-manager.useUserPackages = true;

  home-manager.users.vix_hentx = {
    vix.suites.common.enable = true;
    vix.suites.hyprland.enable = true;
    vix.suites.apps-light.enable = true;
    vix.suites.apps-heavy.enable = true;
    vix.suites.theme-catppuccin.enable = true;
    vix.suites.gaming.enable = true;
    vix.suites.connection.enable = true;
    vix.suites.dev-server.enable = true;
    vix.secrets.enable = true;
    vix.program.ai = {
      enable = true;
      gui.enable = true;
    };
    vix.program.distrobox.enable = true;
    vix.profiles.nvidia.enable = true;

    # 竖屏的有效宽度较窄，只显示工作区、计时器、时钟和退出入口。
    vix.desktop.hyprland.waybar.narrowOutputs = [ "DP-1" "DP-4" ];
    vix.desktop.hyprland.waybar.wideOutputs = [ "eDP-1" "HDMI-A-3" ];

    # 启动时初始化各屏幕的命名工作区，后续仍可自由跨屏移动。
    vix.desktop.hyprland.initialWorkspaces = {
      "DP-1" = "left-1";
      "HDMI-A-3" = "main-1";
      "DP-4" = "right-1";
      "eDP-1" = "laptop-1";
    };

    # 多显示器特调配置
    wayland.windowManager.hyprland.settings.monitor = monitors;
    wayland.windowManager.hyprland.extraConfig = lib.mkAfter ''
      local function has_monitor(name)
        for _, monitor in ipairs(hl.get_monitors()) do
          if monitor.name == name then return true end
        end
        return false
      end

      local function apply_display_layout()
        if has_monitor("HDMI-A-3") then
          hl.monitor({ output = "DP-1", mode = "1920x1080@60", position = "-900x80", scale = 1.2, transform = 1 })
          hl.monitor({ output = "HDMI-A-3", mode = "3840x2160@60", position = "0x0", scale = 1.5 })
          hl.monitor({ output = "DP-4", mode = "1920x1080@60", position = "2560x80", scale = 1.2, transform = 3 })
          hl.monitor({ output = "eDP-1", disabled = true })
        else
          hl.monitor({ output = "DP-1", mode = "1920x1080@60", position = "-1280x180", scale = 1.5, transform = 0 })
          hl.monitor({ output = "eDP-1", mode = "2560x1440@60", position = "0x0", scale = 1.6, transform = 0, disabled = false })
          hl.monitor({ output = "DP-4", mode = "1920x1080@60", position = "1600x180", scale = 1.5, transform = 0 })
        end
      end

      hl.on("hyprland.start", apply_display_layout)
      hl.on("monitor.added", apply_display_layout)
      hl.on("monitor.removed", apply_display_layout)
    '';
  };

  # ── SDDM ────────────────────────────────────────────
  services.displayManager.sddm.settings.General.GreeterEnvironment =
    "QT_SCALE_FACTOR=${toString sddmScale},QT_FONT_DPI=${toString (builtins.floor (sddmScale * 96))}";
  services.xserver.enable = true;
  services.displayManager.sddm.wayland.enable = false;
  services.xserver.displayManager.setupCommands = ''
    xrandr="${pkgs.xrandr}/bin/xrandr"
    connected="$($xrandr --query | ${pkgs.gawk}/bin/awk '$2 == "connected" { print $1 }')"

    for output in $connected; do
      "$xrandr" --output "$output" --off
    done

    hdmi="$(printf '%s\n' "$connected" | ${pkgs.gawk}/bin/awk '/^HDMI-/ { print; exit }')"
    edp="$(printf '%s\n' "$connected" | ${pkgs.gawk}/bin/awk '/^eDP-/ { print; exit }')"
    dps="$(printf '%s\n' "$connected" | ${pkgs.gawk}/bin/awk '/^DP-/ { print }')"

    if [ -n "$hdmi" ]; then
      "$xrandr" --output "$hdmi" --mode 3840x2160 --primary --pos 0x0 --rotate normal
    fi

    if [ -n "$edp" ]; then
      if [ -n "$hdmi" ]; then
        "$xrandr" --output "$edp" --auto --pos 3840x0 --rotate normal
      else
        "$xrandr" --output "$edp" --auto --primary --pos 0x0 --rotate normal
      fi
    fi

    set -- $dps
    if [ -n "$1" ]; then
      "$xrandr" --output "$1" --auto --pos -900x80 --rotate left
    fi
    if [ -n "$2" ]; then
      "$xrandr" --output "$2" --auto --pos 2560x80 --rotate right
    fi
  '';

  vix.system.kmscon.enable = false;

  #keyboard
  boot.extraModprobeConfig = ''
    options hid_apple fnmode=2
  '';

  # ── 硬件 ────────────────────────────────────────────
  hardware.facter.reportPath = ./facter.json;

  boot.kernelParams = [ "nvidia_drm.fbdev=1" ];

  fileSystems."/" = {
    device = "/dev/disk/by-uuid/42f56359-3293-41b2-9815-c4f7e9d34ba9";
    fsType = "btrfs";
    options = [ "subvol=@" "compress=zstd" "noatime" "discard=async" ];
  };

  fileSystems."/nix" = {
    device = "/dev/disk/by-uuid/42f56359-3293-41b2-9815-c4f7e9d34ba9";
    fsType = "btrfs";
    options = [ "subvol=@nix" "compress=zstd" "noatime" "discard=async" ];
  };

  fileSystems."/var/log" = {
    device = "/dev/disk/by-uuid/42f56359-3293-41b2-9815-c4f7e9d34ba9";
    fsType = "btrfs";
    options = [ "subvol=@log" "compress=zstd" "noatime" "discard=async" ];
  };

  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/18AC-8C80";
    fsType = "vfat";
    options = [ "fmask=0022" "dmask=0022" ];
  };

  fileSystems."/home" = {
    device = "/dev/disk/by-uuid/37ba61c1-9d96-4bc3-b204-c2b6b2d4bff4";
    fsType = "ext4";
    options = [ "noatime" ];
  };

  swapDevices = [ ];
}
