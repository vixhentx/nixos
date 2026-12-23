{ config, lib, pkgs, ... }:
let
  cfg = config.vix.program.ai;
  cmds = import ./commands.nix;
  referenceDir = "${config.home.homeDirectory}/reference";

  # Antigravity CLI `command(prefix)` matches literal word prefixes on POSIX
  # shells, and `command(regex:...)` matches regex patterns.
  cmdRule = prefix: "command(${prefix})";
  globToRegex = pattern:
    lib.replaceStrings
      [ "\\" "." "+" "?" "(" ")" "[" "]" "{" "}" "^" "$" "|" "*" ]
      [ "\\\\" "\\." "\\+" "\\?" "\\(" "\\)" "\\[" "\\]" "\\{" "\\}" "\\^" "\\$" "\\|" ".*" ]
      pattern;
  cmdGlobRule = pattern: "command(regex:${globToRegex pattern})";

  # MCP tools to auto-allow: read-only tools across all servers. Write/mutating
  # MCP tools stay gated (ask) to match the command permission policy.
  mcpAllow = [
    # Read-only servers — allow every tool.
    "mcp(context7/*)"
    "mcp(nixos/*)"
    "mcp(fetch/*)"
    "mcp(time/*)"
    "mcp(sequential-thinking/*)"
    "mcp(github/*)"
    # Filesystem — read-only tools.
    "mcp(filesystem/list_allowed_directories)"
    "mcp(filesystem/list_directory)"
    "mcp(filesystem/list_directory_with_sizes)"
    "mcp(filesystem/directory_tree)"
    "mcp(filesystem/get_file_info)"
    "mcp(filesystem/read_file)"
    "mcp(filesystem/read_text_file)"
    "mcp(filesystem/read_multiple_files)"
    "mcp(filesystem/read_media_file)"
    "mcp(filesystem/search_files)"
    # Git — read-only tools.
    "mcp(git/git_status)"
    "mcp(git/git_log)"
    "mcp(git/git_diff)"
    "mcp(git/git_diff_staged)"
    "mcp(git/git_diff_unstaged)"
    "mcp(git/git_show)"
    "mcp(git/git_branch)"
    # Memory — read-only tools.
    "mcp(memory/read_graph)"
    "mcp(memory/search_nodes)"
    "mcp(memory/open_nodes)"
  ];

  # Extra filesystem paths aligned with sharedPrompt and claude.nix.
  fileAllow = [
    "read_file(${referenceDir})"
    "write_file(${cfg.knowledgeBaseDir})"
    "write_file(/tmp)"
  ];

  # Pinned plugin version and static OpenCode v1 model table.
  # Refresh with ./update-opencode-antigravity-models.sh [version|latest].
  opencodeAntigravity = builtins.fromJSON (builtins.readFile ./opencode-antigravity-models.json);
in
{
  config = lib.mkIf (cfg.enable && cfg.antigravity.enable) {
    programs.antigravity-cli = {
      enable = true;
      mutableSettings = true;
      enableMcpIntegration = true;
      context.GEMINI = cfg.sharedPrompt;
      permissions = {
        allow =
          (map cmdRule (cmds.gitRead ++ cmds.nixAllowed ++ cmds.buildTools ++ cmds.readTools ++ cmds.gitManage))
          ++ fileAllow
          ++ mcpAllow;
        deny =
          (map cmdRule cmds.nixDeny)
          ++ (map cmdGlobRule cmds.dangerousDeny)
          ++ [ "write_file(${referenceDir})" ];
      };
    };

    # Antigravity Hub (desktop agent app) has no Home Manager module yet.
    # It shares ~/.gemini/GEMINI.md and ~/.gemini/config/mcp_config.json (merged
    # with runtime changes via mutableSettings = true) managed by
    # programs.antigravity-cli above.
    home.packages = lib.optional cfg.gui.enable pkgs.antigravity-hub;

    programs.opencode.settings = lib.mkIf cfg.opencode.enable {
      plugin = [
        "${opencodeAntigravity.package}@${opencodeAntigravity.version}"
      ];
      provider.google.models = opencodeAntigravity.models;
    };
  };
}
