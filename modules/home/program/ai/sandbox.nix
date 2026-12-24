{ config, lib, pkgs, ... }:
let
  cfg = config.vix.program.ai;
  scfg = cfg.sandbox;
  homeDir = config.home.homeDirectory;

  secretsEnvPath =
    if (config.vix.secrets.enable or false) && (config.age.secrets ? ai-keys-env) then
      config.age.secrets.ai-keys-env.path
    else
      null;

  # Internal git shim placed first in PATH inside the sandbox to reject `git push`
  # even after leading global options (-C, -c, --git-dir, --no-pager, ...).
  gitShim = pkgs.writeShellApplication {
    name = "git";
    runtimeInputs = [ pkgs.git ];
    text = ''
      orig_args=("$@")
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --)
            shift
            break
            ;;
          -C|-c|--git-dir|--work-tree|--namespace|--exec-path|--super-prefix|--config-env|--attr-source)
            shift
            if [[ $# -gt 0 ]]; then
              shift
            fi
            ;;
          -p|--paginate|-P|--no-pager|--no-replace-objects|--bare|--literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs|--no-optional-locks|--no-advice)
            shift
            ;;
          --git-dir=*|--work-tree=*|--namespace=*|--exec-path=*|--super-prefix=*|--config-env=*|--attr-source=*)
            shift
            ;;
          -h|--help|--version)
            exec ${lib.getExe pkgs.git} "''${orig_args[@]}"
            ;;
          -*)
            shift
            ;;
          push)
            echo "error: git push is disabled inside ai-sandbox" >&2
            exit 1
            ;;
          *)
            break
            ;;
        esac
      done

      exec ${lib.getExe pkgs.git} "''${orig_args[@]}"
    '';
  };

  # Pure, tool-agnostic bubblewrap wrapper.
  # Knows nothing about specific AI CLIs, state dirs, or permission-bypass flags.
  aiSandbox = pkgs.writeShellApplication {
    name = "ai-sandbox";
    runtimeInputs = [
      pkgs.bubblewrap
      pkgs.coreutils
      pkgs.git
      pkgs.gnused
    ];
    text = ''
      usage() {
        cat <<'EOF'
      Usage: ai-sandbox [options] [--] <command> [args...]

      Generic bubblewrap (bwrap) sandbox wrapper for NixOS.

      Options:
        --dir PATH        Override workspace root (default: git toplevel or PWD)
        --ro PATH         Bind-mount PATH read-only (repeatable)
        --rw PATH         Bind-mount PATH read-write (repeatable)
        --dev PATH        Bind-mount device node PATH (repeatable, e.g. /dev/ttyACM0)
        --env-file PATH   Source PATH on host side before entering bwrap (repeatable)
        --nix             Bind-mount /nix/var/nix/daemon-socket and profiles
        --wayland         Bind-mount Wayland socket for GUI apps
        --no-net          Add --unshare-net for offline runs
        --unshare-pid     Isolate PID namespace (off by default)
        --dry-run         Print the constructed bwrap command and exit
        --help            Show this help message
      EOF
      }

      dir_override=""
      enable_nix=0
      enable_wayland=0
      disable_net=0
      enable_unshare_pid=0
      dry_run=0
      dev_paths=()
      ro_paths=()
      rw_paths=()
      env_files=()

      while [[ $# -gt 0 ]]; do
        case "$1" in
          --dir)
            [[ $# -ge 2 ]] || { echo "error: --dir requires a path" >&2; exit 2; }
            dir_override="$2"
            shift 2
            ;;
          --ro)
            [[ $# -ge 2 ]] || { echo "error: --ro requires a path" >&2; exit 2; }
            ro_paths+=("$2")
            shift 2
            ;;
          --rw)
            [[ $# -ge 2 ]] || { echo "error: --rw requires a path" >&2; exit 2; }
            rw_paths+=("$2")
            shift 2
            ;;
          --dev)
            [[ $# -ge 2 ]] || { echo "error: --dev requires a path" >&2; exit 2; }
            dev_paths+=("$2")
            shift 2
            ;;
          --env-file)
            [[ $# -ge 2 ]] || { echo "error: --env-file requires a path" >&2; exit 2; }
            env_files+=("$2")
            shift 2
            ;;
          --nix)
            enable_nix=1
            shift
            ;;
          --wayland)
            enable_wayland=1
            shift
            ;;
          --no-net)
            disable_net=1
            shift
            ;;
          --unshare-pid)
            enable_unshare_pid=1
            shift
            ;;
          --dry-run)
            dry_run=1
            shift
            ;;
          --help|-h)
            usage
            exit 0
            ;;
          --)
            shift
            break
            ;;
          -*)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
          *)
            break
            ;;
        esac
      done

      if [[ $# -eq 0 ]]; then
        usage >&2
        exit 2
      fi

      cmd=("$@")

      # ── Resolve active workspace / git worktree root ────────────────
      if [[ -n "$dir_override" ]]; then
        worktree_dir="$(realpath "$dir_override")"
      else
        worktree_dir="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
        worktree_dir="$(realpath "$worktree_dir")"
      fi

      if [[ ! -d "$worktree_dir" ]]; then
        echo "error: directory does not exist: $worktree_dir" >&2
        exit 1
      fi

      # ── Optional host-side env files (e.g. agenix secrets) ──────────
      for env_file in "''${env_files[@]}"; do
        if [[ -r "$env_file" ]]; then
          set -a
          # shellcheck disable=SC1090
          . "$env_file"
          set +a
        else
          echo "warning: env file not readable, skipping: $env_file" >&2
        fi
      done

      # ── Base bwrap arguments ────────────────────────────────────────
      # NOTE: --tmpfs /run MUST precede --ro-bind /run/current-system.
      # ── Runtime dir ─────────────────────────────────────────────────
      # /run is a tmpfs, so the host's /run/user/UID does not exist inside.
      # Recreate it (private, 0700) and always export XDG_RUNTIME_DIR.
      runtime_dir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

      bwrap_args=(
        bwrap
        --ro-bind /nix /nix
        --tmpfs /run
        --ro-bind /run/current-system /run/current-system
        --perms 0700 --dir "$runtime_dir"
        --setenv XDG_RUNTIME_DIR "$runtime_dir"
        # Host-only sockets are not mounted; avoid dangling references / leaking agents.
        --unsetenv SSH_AUTH_SOCK
        --unsetenv DBUS_SESSION_BUS_ADDRESS
        --ro-bind-try /etc/profiles /etc/profiles
        --ro-bind-try /etc/resolv.conf /etc/resolv.conf
        --ro-bind-try /etc/ssl /etc/ssl
        --ro-bind-try /etc/static /etc/static
        --ro-bind-try /etc/passwd /etc/passwd
        --ro-bind-try /etc/group /etc/group
        --ro-bind-try /etc/hosts /etc/hosts
        --ro-bind-try /etc/nsswitch.conf /etc/nsswitch.conf
        --ro-bind-try /etc/localtime /etc/localtime
        --symlink ${lib.escapeShellArg (lib.getExe pkgs.bash)} /bin/sh
        --symlink ${lib.escapeShellArg (lib.getExe' pkgs.coreutils "env")} /usr/bin/env
        --proc /proc
        --dev /dev
        --tmpfs /tmp
        --tmpfs "$HOME"
        --die-with-parent
      )

      if [[ "$enable_unshare_pid" -eq 1 ]]; then
        bwrap_args+=(--unshare-pid)
      fi

      if [[ "$disable_net" -eq 1 ]]; then
        bwrap_args+=(--unshare-net)
      fi

      # ── Active workspace ────────────────────────────────────────────
      bwrap_args+=(--bind "$worktree_dir" "$worktree_dir")

      # ── Git worktree isolation (RW active worktree, RO siblings) ────
      git_dot="$worktree_dir/.git"
      if [[ -f "$git_dot" ]]; then
        gitdir_raw="$(sed -n 's/^gitdir:[[:space:]]*//p' "$git_dot" | head -n1)"
        if [[ -n "$gitdir_raw" ]]; then
          if [[ "$gitdir_raw" = /* ]]; then
            gitdir="$(realpath "$gitdir_raw")"
          else
            gitdir="$(realpath "$worktree_dir/$gitdir_raw")"
          fi

          if [[ -f "$gitdir/commondir" ]]; then
            commondir_raw="$(head -n1 "$gitdir/commondir")"
            if [[ "$commondir_raw" = /* ]]; then
              commondir="$(realpath "$commondir_raw")"
            else
              commondir="$(realpath "$gitdir/$commondir_raw")"
            fi

            if [[ -d "$commondir" ]]; then
              bwrap_args+=(--bind "$commondir" "$commondir")
              if [[ -d "$commondir/worktrees" ]]; then
                # Keep sibling worktrees' metadata read-only; re-bind only this worktree RW.
                bwrap_args+=(--ro-bind "$commondir/worktrees" "$commondir/worktrees")
              fi
            fi
          fi

          if [[ -d "$gitdir" ]]; then
            bwrap_args+=(--bind "$gitdir" "$gitdir")
          fi
        fi
      fi

      # Inherit git identity without exposing ~/.ssh, ~/.gnupg, ~/.config/gh, or ~/.git-credentials
      bwrap_args+=(
        --ro-bind-try "$HOME/.config/git" "$HOME/.config/git"
        --ro-bind-try "$HOME/.gitconfig" "$HOME/.gitconfig"
      )

      # ── Caller-specified binds ──────────────────────────────────────
      for p in "''${ro_paths[@]}"; do
        if [[ -e "$p" ]]; then
          bwrap_args+=(--ro-bind "$p" "$p")
        else
          echo "warning: path not found, skipping --ro: $p" >&2
        fi
      done
      for p in "''${rw_paths[@]}"; do
        if [[ -e "$p" ]]; then
          bwrap_args+=(--bind "$p" "$p")
        else
          echo "warning: path not found, skipping --rw: $p" >&2
        fi
      done
      for dev in "''${dev_paths[@]}"; do
        if [[ -e "$dev" ]]; then
          bwrap_args+=(--dev-bind "$dev" "$dev")
        else
          echo "warning: device not found, skipping --dev: $dev" >&2
        fi
      done

      if [[ "$enable_nix" -eq 1 ]]; then
        bwrap_args+=(
          --bind-try /nix/var/nix/daemon-socket /nix/var/nix/daemon-socket
          --ro-bind-try /nix/var/nix/profiles /nix/var/nix/profiles
        )
      fi

      if [[ "$enable_wayland" -eq 1 && -n "''${WAYLAND_DISPLAY:-}" ]]; then
        wl_sock="$runtime_dir/$WAYLAND_DISPLAY"
        if [[ -S "$wl_sock" ]]; then
          bwrap_args+=(
            --bind "$wl_sock" "$wl_sock"
            --setenv WAYLAND_DISPLAY "$WAYLAND_DISPLAY"
          )
        else
          echo "warning: Wayland socket not found, skipping: $wl_sock" >&2
        fi
      fi

      # ── Git push defense in depth (shim + pushInsteadOf) ────────────
      cfg_idx="''${GIT_CONFIG_COUNT:-0}"
      add_git_cfg() {
        bwrap_args+=(
          --setenv "GIT_CONFIG_KEY_$cfg_idx" "$1"
          --setenv "GIT_CONFIG_VALUE_$cfg_idx" "$2"
        )
        cfg_idx=$((cfg_idx + 1))
      }
      add_git_cfg "credential.helper" ""
      add_git_cfg "url.sandbox-push-blocked://.pushInsteadOf" "https://"
      add_git_cfg "url.sandbox-push-blocked://.pushInsteadOf" "http://"
      add_git_cfg "url.sandbox-push-blocked://.pushInsteadOf" "ssh://"
      add_git_cfg "url.sandbox-push-blocked://.pushInsteadOf" "git://"
      add_git_cfg "url.sandbox-push-blocked://.pushInsteadOf" "git@"

      bwrap_args+=(
        --setenv GIT_CONFIG_COUNT "$cfg_idx"
        --setenv PATH "${gitShim}/bin:$PATH"
        --chdir "$worktree_dir"
        --
        "''${cmd[@]}"
      )

      if [[ "$dry_run" -eq 1 ]]; then
        printf '%q ' "''${bwrap_args[@]}"
        printf '\n'
        exit 0
      fi

      exec "''${bwrap_args[@]}"
    '';
  };

  # Shared mounts injected by the per-tool wrapper layer (not hardcoded in ai-sandbox).
  sharedRoBinds =
    lib.optional scfg.mountReferenceReadOnly "${homeDir}/reference"
    ++ scfg.extraRoBinds;

  sharedRwDirs =
    lib.optionals scfg.mountKnowledgeBase (
      [ cfg.knowledgeBaseDir ]
      ++ lib.optional cfg.mcp.memory.enable (dirOf cfg.memoryFile)
    )
    ++ scfg.caches
    ++ scfg.extraRwBinds;

  # Per-tool launcher layer: supplies state mounts, agenix env file, and bypass flags.
  mkToolSandboxWrapper = { name, command, bypassArgs ? [ ], rwDirs ? [ ], rwFiles ? [ ] }:
    let
      allRwDirs = rwDirs ++ sharedRwDirs;
    in
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [ aiSandbox pkgs.coreutils ];
      text = ''
        args=()
        ${lib.optionalString (secretsEnvPath != null) ''
          args+=(--env-file "${secretsEnvPath}")
        ''}
        ${lib.concatMapStringsSep "\n" (p: ''
          args+=(--ro ${lib.escapeShellArg p})
        '') sharedRoBinds}
        ${lib.concatMapStringsSep "\n" (d: ''
          mkdir -p ${lib.escapeShellArg d}
          args+=(--rw ${lib.escapeShellArg d})
        '') allRwDirs}
        ${lib.concatMapStringsSep "\n" (f: ''
          if [[ -e ${lib.escapeShellArg f} ]]; then
            args+=(--rw ${lib.escapeShellArg f})
          fi
        '') rwFiles}

        exec ${lib.getExe aiSandbox} "''${args[@]}" -- \
          ${command} \
          ${lib.escapeShellArgs bypassArgs} \
          "$@"
      '';
    };
in
{
  options.vix.program.ai.sandbox = {
    enable = lib.mkEnableOption "bubblewrap sandbox wrapper for AI CLI tools" // { default = true; };

    mountReferenceReadOnly = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Mount ~/reference read-only inside AI tool sandbox wrappers.";
    };

    mountKnowledgeBase = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Mount the shared AI knowledge base (and memory graph directory when enabled) read-write inside AI tool sandbox wrappers.";
    };

    caches = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "${homeDir}/.cache/ccache"
        "${homeDir}/.nuget"
        "${homeDir}/.cache/uv"
      ];
      description = "Persistent cache directories bind-mounted read-write into AI tool sandbox wrappers.";
    };

    extraRoBinds = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional paths bind-mounted read-only when present.";
    };

    extraRwBinds = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional paths bind-mounted read-write when present.";
    };
  };

  config = lib.mkIf (cfg.enable && scfg.enable) {
    home.packages =
      [ aiSandbox ]
      ++ lib.optional cfg.antigravity.enable (mkToolSandboxWrapper {
        name = "agy-sandbox";
        command = "agy";
        bypassArgs = [ "--dangerously-skip-permissions" ];
        rwDirs = [ "${homeDir}/.gemini" ];
      })
      ++ lib.optional cfg.claude.enable (mkToolSandboxWrapper {
        name = "claude-sandbox";
        command = lib.escapeShellArg (lib.getExe' pkgs.claude-code "claude");
        bypassArgs = [ "--dangerously-skip-permissions" ];
        rwDirs = [ "${homeDir}/.claude" ];
        rwFiles = [ "${homeDir}/.claude.json" ];
      })
      ++ lib.optional cfg.codex.enable (mkToolSandboxWrapper {
        name = "codex-sandbox";
        command = lib.escapeShellArg (lib.getExe' pkgs.codex "codex");
        bypassArgs = [ "--dangerously-bypass-approvals-and-sandbox" ];
        rwDirs = [ "${homeDir}/.codex" ];
      })
      ++ lib.optional cfg.opencode.enable (mkToolSandboxWrapper {
        name = "opencode-sandbox";
        command = lib.escapeShellArg (lib.getExe' pkgs.opencode "opencode");
        bypassArgs = [ "--auto" ];
        rwDirs = [
          "${homeDir}/.config/opencode"
          "${homeDir}/.local/share/opencode"
          "${homeDir}/.local/state/opencode"
          "${homeDir}/.cache/opencode"
        ];
      })
      ++ lib.optional cfg.aider.enable (mkToolSandboxWrapper {
        name = "aider-sandbox";
        command = lib.escapeShellArg (lib.getExe' pkgs.aider-chat "aider");
        bypassArgs = [ "--yes-always" ];
        rwDirs = [ "${homeDir}/.config/aider" ];
        rwFiles = [ "${homeDir}/.aider.conf.yml" ];
      });
  };
}
