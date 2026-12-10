# Bash configuration for all users
{
  config,
  lib,
  pkgs,
  ...
}:

{
  programs.bash = {
    enable = true;

    # Disable home-manager's bash completion - it generates code using the -v operator
    # which requires bash 4.2+, but macOS /bin/bash is 3.2 and hangs on syntax errors
    enableCompletion = false;

    # Override default shellOptions to be compatible with macOS's ancient bash 3.2
    # Default includes globstar/checkjobs which require bash 4.0+
    # Bash 4+ features are added in initExtra with version guards
    shellOptions = [
      "histappend"
      "checkwinsize"
      "extglob"
      # globstar - bash 4.0+ only, added in initExtra
      # checkjobs - bash 4.0+ only, added in initExtra
    ];

    shellAliases = {
      # Basic aliases
      ll = "ls -l";
      la = "ls -la";
      lt = "ls -ltr";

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

      # Pay respects (thefuck replacement)
      fuck = "pay-respects";
      pr = "pay-respects";
    };

    historyControl = [ ]; # Empty array means no history control (keep all duplicates)
    historyFile = "${config.home.homeDirectory}/.bash_history";
    # Use large values instead of -1; HISTSIZE=-1 only works in bash 4.3+ and hangs bash 3.2
    historyFileSize = 10000000;
    historySize = 10000000;

    initExtra = ''
      # Enable bash 4.0+ features if available (macOS ships bash 3.2)
      if [[ ''${BASH_VERSINFO[0]} -ge 4 ]]; then
        shopt -s globstar     # ** recursive glob
        shopt -s checkjobs    # Warn before exit with running jobs

        # Bash completion - use ''${var+x} pattern which works in bash 3.2+
        # (the -v operator requires bash 4.2+ and causes parse errors in older bash)
        if [[ -z "''${BASH_COMPLETION_VERSINFO+x}" ]]; then
          source "${pkgs.bash-completion}/etc/profile.d/bash_completion.sh"
        fi
      fi

      # Bash history options - use large values for bash 3.2 compat (HISTSIZE=-1 requires bash 4.3+)
      if [[ ''${BASH_VERSINFO[0]} -ge 4 && ''${BASH_VERSINFO[1]} -ge 3 ]] || [[ ''${BASH_VERSINFO[0]} -ge 5 ]]; then
        export HISTSIZE=-1              # Unlimited history in memory (bash 4.3+)
        export HISTFILESIZE=-1          # Unlimited history file size (bash 4.3+)
      else
        export HISTSIZE=10000000        # Large history for bash 3.2
        export HISTFILESIZE=10000000
      fi
      export HISTTIMEFORMAT="%F %T "    # Add timestamps to history
      shopt -s histappend               # Append to history, don't overwrite
      shopt -s cmdhist                  # Save multi-line commands as single entry

      # Save history after each command (bash 4+ only - history manipulation can hang bash 3.2)
      if [[ ''${BASH_VERSINFO[0]} -ge 4 ]]; then
        PROMPT_COMMAND="history -a; history -c; history -r''${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
      fi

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
      # Same problem as the zsh guard: a TUI that exits without disabling
      # mouse reporting leaves modes 1000/1002/1003 + 1006 on, and tmux with
      # `mouse on` then forwards raw SGR mouse reports into the shell, which
      # show up as literal "65;88;41M..." text when scrolling or dragging.
      __reset_mouse_tracking() {
        [[ -t 1 ]] || return 0
        printf '\e[?1000l\e[?1002l\e[?1003l\e[?1005l\e[?1006l\e[?1015l\e[?1016l'
      }
      PROMPT_COMMAND="__reset_mouse_tracking''${PROMPT_COMMAND:+; $PROMPT_COMMAND}"

      # Ensure terminfo is available
      export TERMINFO_DIRS="$HOME/.nix-profile/share/terminfo:${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin "/usr/share/terminfo:"}${pkgs.ncurses}/share/terminfo"

      # Fix backspace key
      stty erase '^?'

      # Source Nix daemon if available
      if [[ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]]; then
        . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
        . /nix/var/nix/profiles/default/etc/profile.d/nix.sh
      fi

      # AWS Configuration
      export AWS_PAGER=""

      # Source environment files
      for env_file in github-token infracost-api-key pypi-token deadmansnitch-api-key claude-primary-token claude-secondary-token claude-quantierra-token claude-quantierra2-token claude-quantierra-brady-token openrouter-key huggingface-token cloudflare-token; do
        if [[ -f ~/.config/environment.d/$env_file.sh ]]; then
          source ~/.config/environment.d/$env_file.sh 2>/dev/null || true
        fi
      done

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
    '';
  };
}
