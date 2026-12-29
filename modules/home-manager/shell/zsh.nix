# Zsh configuration for all users
{
  config,
  lib,
  pkgs,
  ...
}:

let
  homeDir = config.home.homeDirectory;

  # Clean both per-user Nix profiles (including home-manager / nix profile
  # generations) and system profiles, then run a full store GC. Running only
  # `sudo nix-collect-garbage -d` leaves user generations rooted in
  # ~/.local/state/nix/profiles and /nix/var/nix/profiles/per-user/*.
  nixCleanup = pkgs.writeShellScript "nix-cleanup" ''
    set -euo pipefail
    export PATH="$PATH:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin"

    before=$(df -k /nix/store 2>/dev/null | tail -1 | awk '{print $4}')

    if [ "$(id -u)" != "0" ]; then
      nix-collect-garbage -d || true
      rm -rf "$HOME/.cache/nix"
    fi

    gc_all='
      export PATH="$PATH:/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin"
      for dir in /home/*/.local/state/nix/profiles /Users/*/.local/state/nix/profiles /nix/var/nix/profiles/per-user/*; do
        [ -d "$dir" ] || continue
        for p in "$dir"/*; do
          [ -L "$p" ] || continue
          case "$p" in
            *-link) continue ;;
          esac
          nix-env --profile "$p" --delete-generations old 2>/dev/null || true
        done
      done
      nix-collect-garbage -d
    '

    if [ "$(id -u)" = "0" ]; then
      bash -c "$gc_all"
    else
      sudo bash -c "$gc_all"
    fi

    after=$(df -k /nix/store 2>/dev/null | tail -1 | awk '{print $4}')
    if [ -n "$before" ] && [ -n "$after" ]; then
      echo "Disk freed: $(((after - before) / 1024)) MiB"
    fi
  '';
in
{
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    syntaxHighlighting.enable = true;

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"
        "npm"
        "python"
        "sudo"
        "tmux"
        "z"
      ]
      ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
        "systemd"
      ];
      theme = "robbyrussell";
    };

    shellAliases = {
      # eza aliases (modern ls replacement with ls-compatible shortcuts)
      ll = "eza -l";
      la = "eza -la";
      lt = "eza -l --sort=modified";
      ltr = "eza -l --sort=modified --reverse";
      lart = "eza -la --sort=modified --reverse"; # Your favorite!
      l = "eza -l";
      tree = "eza --tree";

      # Modern replacements
      # cat = "bat";
      # find = "fd";
      # ps = "procs";

      # Git aliases
      g = "git";
      gs = "git status";
      ga = "git add";
      gc = "git commit";
      gp = "git push";
      gl = "git log";
      gd = "git diff";

      # System management
      cleanup = "${nixCleanup}";

      # Utility aliases
      search = "rg -p --glob '!node_modules/*' $@";
      diff = "difft";

      # Pay respects (thefuck replacement)
      fuck = "pay-respects";
      pr = "pay-respects";
    };

    history = {
      size = 2147483647; # Maximum integer value for unlimited history
      save = 2147483647; # Maximum integer value for unlimited saves
      path = "${homeDir}/.zsh_history";
      extended = true; # Save timestamps
      ignoreDups = false; # Keep duplicate entries
      share = true; # Share history between sessions
    };

    initContent = ''
      # Increase file descriptor limit for Nix operations (especially on macOS)
      ulimit -n 10240 2>/dev/null || true

      # Add ~/.local/bin for pipx, ~/.claude/local for Claude CLI, and
      # ~/.bun/bin for globally installed bun binaries (bun add -g)
      export PATH="$HOME/.bun/bin:$HOME/.local/bin:$HOME/.claude/local:$PATH"

      # Disable Nix hyperlinks in error messages (prevents underlined text)
      export NIX_DONT_HYPERLINK=1

      # Disable exit confirmation (no "you have running jobs" or "you have stopped jobs" warnings)
      setopt NO_CHECK_JOBS
      setopt NO_HUP

      # ZSH Options
      # Note: SHARE_HISTORY is enabled via programs.zsh.history.share = true
      # This automatically handles appending and sharing, so we don't set APPEND_HISTORY
      setopt INC_APPEND_HISTORY      # Write to history file immediately
      setopt NO_HIST_IGNORE_ALL_DUPS # Keep all duplicate entries
      setopt HIST_REDUCE_BLANKS      # Remove superfluous blanks
      setopt NO_HIST_SAVE_NO_DUPS    # Save duplicate entries
      setopt NO_HIST_FIND_NO_DUPS    # Display duplicates when searching
      setopt EXTENDED_HISTORY        # Save timestamp with commands
      # SHARE_HISTORY is already set by home-manager from programs.zsh.history.share = true

      # Fix terminal issues
      if [[ "$TERM" == "alacritty" ]]; then
        export TERM=xterm-256color
      fi

      # Handle Ghostty terminal
      if [[ "$TERM" == "xterm-ghostty" ]]; then
        if ! infocmp xterm-ghostty >/dev/null 2>&1; then
          export TERM=xterm-256color
        fi
      fi

      # --- Stale mouse-tracking guard -------------------------------------
      # A TUI that dies without cleaning up (nvim/fzf killed, a dropped ssh
      # link, a crashed pager) leaves DEC private modes 1000/1002/1003 + 1006
      # enabled for that pane. With `set -g mouse on`, tmux then keeps
      # forwarding raw SGR mouse reports (ESC [ < b;x;y M) into the pane.
      # zle swallows the "ESC [ <" prefix as an unknown key sequence and
      # inserts the remainder literally, so scrolling or dragging types
      # garbage like "65;88;41M65;88;41M..." at the prompt.
      # Clearing the modes before every prompt tells tmux (or the terminal
      # directly) that this pane no longer wants mouse events.
      autoload -Uz add-zsh-hook
      __reset_mouse_tracking() {
        [[ -t 1 ]] || return
        # 1000 normal, 1002 button-event, 1003 any-event,
        # 1005 utf8-ext, 1006 SGR, 1015 urxvt-ext, 1016 SGR-pixel
        printf '\e[?1000l\e[?1002l\e[?1003l\e[?1005l\e[?1006l\e[?1015l\e[?1016l'
      }
      add-zsh-hook precmd __reset_mouse_tracking

      # Ensure terminfo is available
      export TERMINFO_DIRS="$HOME/.nix-profile/share/terminfo:${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin "/usr/share/terminfo:"}${pkgs.ncurses}/share/terminfo"

      # Fix backspace key
      stty erase '^?'

      # Nix shell helper
      shell() {
        nix-shell '<nixpkgs>' -A "$1"
      }

      # ls wrapper function to translate GNU ls flags to eza
      # Remove any existing ls alias first
      unalias ls 2>/dev/null || true

      ls() {
        local args=()
        local sort_by_time=false
        local reverse=false

        # Parse arguments, translating GNU ls flags into eza equivalents
        for arg in "$@"; do
          if [[ "$arg" == --* ]]; then
            args+=("$arg")
            continue
          fi

          if [[ "$arg" == "-"* ]]; then
            local stripped="''${arg#-}"
            local keep_flags=""
            for ((i = 0; i < ''${#stripped}; i++)); do
              case "''${stripped:$i:1}" in
                t) sort_by_time=true ;; # handled separately to map to eza sort
                r) reverse=true ;;
                *) keep_flags+="''${stripped:$i:1}" ;;
              esac
            done
            [[ -n "$keep_flags" ]] && args+=("-$keep_flags")
          else
            args+=("$arg")
          fi
        done

        if $sort_by_time; then
          args+=(--sort=modified)
          # eza sorts oldest->newest by default; align -t with ls (newest first)
          if ! $reverse; then
            args+=(--reverse)
          fi
        elif $reverse; then
          args+=(--reverse)
        fi

        ${pkgs.eza}/bin/eza "''${args[@]}"
      }

      # Source Nix daemon if available
      if [[ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]]; then
        . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
        . /nix/var/nix/profiles/default/etc/profile.d/nix.sh
      fi

      # Source environment files (with race condition protection)
      for env_file in github-token infracost-api-key pypi-token deadmansnitch-api-key claude-primary-token claude-secondary-token claude-quantierra-token claude-quantierra2-token claude-quantierra-brady-token openrouter-key huggingface-token cloudflare-token; do
        if [[ -f ~/.config/environment.d/$env_file.sh ]]; then
          source ~/.config/environment.d/$env_file.sh 2>/dev/null || true
        fi
      done

      # AWS Configuration
      export AWS_PAGER=""

      aws-profile() {
        unset AWS_PROFILE AWS_EB_PROFILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
        local profile_name="$1"
        local token_code="$2"
        export AWS_PROFILE="$profile_name"
        export SOURCE_AWS_PROFILE="$AWS_PROFILE"
        export AWS_EB_PROFILE="$profile_name"
        export SOURCE_AWS_EB_PROFILE="$AWS_EB_PROFILE"
        caller_identity="$(aws sts get-caller-identity)"
        account_number="$(echo $caller_identity | jq -r '.Account')"
        arn="$(echo $caller_identity | jq -r '.Arn')"
        mfa="$(echo $arn | sed 's|\:user/|\:mfa/|g')"
        export SOURCE_AWS_PROFILE SOURCE_AWS_EB_PROFILE AWS_PROFILE AWS_EB_PROFILE
        if [ -n "$token_code" ]; then
          AWS_CREDENTIALS="$(aws sts get-session-token --serial-number "$mfa" --token-code "$token_code")"
          export AWS_ACCESS_KEY_ID="$(echo "$AWS_CREDENTIALS" | jq -r '.Credentials.AccessKeyId')"
          export SOURCE_AWS_ACCESS_KEY="$AWS_ACCESS_KEY_ID"
          export AWS_SECRET_ACCESS_KEY="$(echo "$AWS_CREDENTIALS" | jq -r '.Credentials.SecretAccessKey')"
          export SOURCE_AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY"
          export AWS_SESSION_TOKEN="$(echo "$AWS_CREDENTIALS" | jq -r '.Credentials.SessionToken')"
          export SOURCE_AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN"
        fi
        echo "Using AWS Account: $account_number ($profile_name) - ARN: $arn"
      }

      aws-role() {
        local role_arn="$1"
        eval $(aws sts assume-role --role-arn "$role_arn" --role-session-name "$USER@$HOST" | jq -r '.Credentials | @sh "export AWS_ACCESS_KEY_ID=\(.AccessKeyId)", @sh "export AWS_SECRET_ACCESS_KEY=\(.SecretAccessKey)", @sh "export AWS_SESSION_TOKEN=\(.SessionToken)"')
        aws sts get-caller-identity
      }

      aws-no-role() {
        export AWS_PROFILE="$SOURCE_AWS_PROFILE"
        export AWS_EB_PROFILE="$SOURCE_AWS_EB_PROFILE"
        export AWS_ACCESS_KEY_ID="$SOURCE_AWS_ACCESS_KEY_ID"
        export AWS_SECRET_ACCESS_KEY="$SOURCE_AWS_SECRET_ACCESS_KEY"
        export AWS_SESSION_TOKEN="$SOURCE_AWS_SESSION_TOKEN"
      }

      # Claude Code account switching
      claude-profile() {
        local profile_name="$1"
        case "$profile_name" in
          primary|1)
            unset ANTHROPIC_API_KEY
            export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN_PRIMARY"
            export CLAUDE_CURRENT_PROFILE="primary"
            echo "Switched to Claude primary account (OAuth)"
            ;;
          secondary|2)
            unset ANTHROPIC_API_KEY
            export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN_SECONDARY"
            export CLAUDE_CURRENT_PROFILE="secondary"
            echo "Switched to Claude secondary account (OAuth)"
            ;;
          quantierra|3)
            unset ANTHROPIC_API_KEY
            export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA"
            export CLAUDE_CURRENT_PROFILE="quantierra"
            echo "Switched to Claude Quantierra account (OAuth)"
            ;;
          quantierra2|4)
            unset ANTHROPIC_API_KEY
            export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA2"
            export CLAUDE_CURRENT_PROFILE="quantierra2"
            echo "Switched to Claude Quantierra 2 account (OAuth)"
            ;;
          quantierra-brady|5)
            unset ANTHROPIC_API_KEY
            export CLAUDE_CODE_OAUTH_TOKEN="$CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA_BRADY"
            export CLAUDE_CURRENT_PROFILE="quantierra-brady"
            echo "Switched to Claude Quantierra Brady account (OAuth)"
            ;;
          api)
            unset CLAUDE_CODE_OAUTH_TOKEN
            if [[ -f ~/.config/environment.d/anthropic-key.sh ]]; then
              source ~/.config/environment.d/anthropic-key.sh
              export CLAUDE_CURRENT_PROFILE="api"
              echo "Switched to Anthropic API key"
            else
              echo "Error: anthropic-key.sh not found"
              return 1
            fi
            ;;
          none|unset|off|0)
            unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CURRENT_PROFILE
            echo "All Claude credentials unset"
            ;;
          status|s)
            echo "Profile:  ''${CLAUDE_CURRENT_PROFILE:-none}"
            echo "OAuth:    $([[ -n "''${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] && echo "set (...''${CLAUDE_CODE_OAUTH_TOKEN: -8})" || echo "unset")"
            echo "API key:  $([[ -n "''${ANTHROPIC_API_KEY:-}" ]] && echo "set (...''${ANTHROPIC_API_KEY: -8})" || echo "unset")"
            ;;
          ""|*)
            echo "Usage: claude-profile {primary|secondary|quantierra|quantierra2|quantierra-brady|api|none|status|1|2|3|4|5|s|0}"
            echo ""
            echo "Profile:  ''${CLAUDE_CURRENT_PROFILE:-none}"
            echo "OAuth:    $([[ -n "''${CLAUDE_CODE_OAUTH_TOKEN:-}" ]] && echo "set (...''${CLAUDE_CODE_OAUTH_TOKEN: -8})" || echo "unset")"
            echo "API key:  $([[ -n "''${ANTHROPIC_API_KEY:-}" ]] && echo "set (...''${ANTHROPIC_API_KEY: -8})" || echo "unset")"
            [[ -n "$profile_name" ]] && return 1
            ;;
        esac
      }

      # Every host starts with NO Claude profile (credentials unset) — run
      # `claude-profile {primary|secondary|quantierra|quantierra2|quantierra-brady|api}` to pick one per shell.
      unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY CLAUDE_CURRENT_PROFILE

      # Open remote directory in local VS Code via Remote-SSH
      rcode() {
        local host="$1"
        local dir="''${2:-/home/jamesbrink}"
        if [[ -z "$host" ]]; then
          echo "Usage: rcode <host> [path]"
          echo "  Opens a remote directory in local VS Code via Remote-SSH"
          echo "  Example: rcode hal9000 /home/jamesbrink/projects"
          return 1
        fi
        code --remote "ssh-remote+$host" "$dir"
      }

      # Ghostty SSH helper
      ghostty-ssh-setup() {
        local host="$1"
        if [[ -z "$host" ]]; then
          echo "Usage: ghostty-ssh-setup <hostname>"
          echo "       ghostty-ssh-setup all  # Setup on all known hosts"
          return 1
        fi
        
        setup_single_host() {
          local target="$1"
          echo -n "Setting up Ghostty terminfo on $target... "
          
          if ! command -v infocmp >/dev/null 2>&1; then
            echo "SKIP (infocmp not found)"
            return 1
          fi
          
          if ! infocmp xterm-ghostty >/dev/null 2>&1; then
            echo "SKIP (xterm-ghostty not found locally)"
            return 1
          fi
          
          if ssh -o ConnectTimeout=5 "$target" "infocmp xterm-ghostty" >/dev/null 2>&1; then
            echo "already installed"
            return 0
          fi
          
          if infocmp -x xterm-ghostty | ssh -o ConnectTimeout=5 "$target" -- tic -x - 2>/dev/null; then
            echo "✓"
            return 0
          else
            echo "✗ (failed)"
            return 1
          fi
        }
        
        if [[ "$host" == "all" ]]; then
          echo "Setting up Ghostty terminfo on all configured hosts..."
          local hosts=(alienware hal9000 n100-01 n100-02 n100-03 n100-04 halcyon bender derp)
          for h in ''${hosts[@]}; do
            setup_single_host "$h"
          done
        else
          setup_single_host "$host"
        fi
      }
    '';
  };
}
