{ config, lib, pkgs, ... }:
let
  cfg = config.vix.program.ai;
in
{
  config = lib.mkIf (cfg.enable && cfg.antigravity.enable) {
    home.packages = [ pkgs.antigravity-cli ];

    programs.opencode.settings.plugin = lib.mkIf cfg.opencode.enable [
      "opencode-antigravity-auth@2.1.2"
    ];
  };
}
