{ config, lib, pkgs, ... }:

let
  cfg = config.vix.suites.apps-light;
in
{
  options.vix.suites.apps-light = {
    enable = lib.mkEnableOption "Lightweight desktop suite (NixOS level)";
  };

  config = lib.mkIf cfg.enable {
    virtualisation.podman.enable = true;
    virtualisation.docker.enable = true;

    # app image support
    programs.appimage = {
      enable = true;
      binfmt = true;
      package = pkgs.appimage-run.override {
        extraPkgs = (pkgs: with pkgs; [
          pcre2
          glycin-loaders
          bubblewrap
        ]);
      };
    };
  };

}
