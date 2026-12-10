# Linux-specific user configuration
{
  config,
  pkgs,
  lib,
  inputs ? { },
  secretsPath ? null,
  ...
}:

let
  # Get inputs from module args if not passed as parameter
  effectiveInputs = if inputs != { } then inputs else config._module.args.inputs or { };
  # Use the secretsPath from function arguments if available, otherwise try from module args
  effectiveSecretsPath =
    if secretsPath != null then
      secretsPath
    else if (config._module.args.secretsPath or null) != null then
      config._module.args.secretsPath
    else if (effectiveInputs.secrets or null) != null then
      effectiveInputs.secrets
    else
      "./secrets"; # Fallback for remote deployments
  unstablePkgs = config._module.args.unstablePkgs or pkgs.unstablePkgs or pkgs;
  unstable = unstablePkgs;
in
{
  imports = [
    ./jamesbrink-shared.nix
    ../../modules/claude-desktop.nix
    ../../modules/ghostty-terminfo.nix
  ];

  # Linux user configuration
  users.users.jamesbrink = {
    isNormalUser = true;
    uid = 1000;
    description = "James Brink";
    createHome = true;
    homeMode = "711";
    hashedPasswordFile = config.age.secrets."jamesbrink-hashed-password".path;
    extraGroups = [
      "docker"
      "incus-admin"
      "kvm"
      "libvirtd"
      "mold"
      "networkmanager"
      "podman"
      "qemu-libvirtd"
      "wheel"
      "input"
    ];
    shell = pkgs.zsh;
    useDefaultShell = true;
    openssh.authorizedKeys.keys = [
      # SSH public keys for user jamesbrink
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIL/oRSpEnuE4edzkc7VHhIhe9Y4tTTjl/9489JjC19zY jamesbrink@darkstarmk6mod1"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBQdtaj2iZIndBqpu9vlSxRFgvLxNEV2afiqqdznsrEh jamesbrink@MacBook-Pro"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKkGQPzTxSwBg/2h9H1xAPkUACIP7Mh+lT4d+PibPW47 jamesbrink@nixos"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDmcoMbMstPPKsGH0oQLv8N6WgDSt8jvqcXpPfNkzAMq jamesbrink@bender.local"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIArPfE2X8THR73peLxwMfd4uCXH8A3moM/T1l+HvgDva" # ViteTunnel
      # System keys
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIARkb1kXdTi41j9j9JLPtY1+HxskjrSCkqyB5Dx0vcqj root@Alienware15R4"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHkFHSY+3XcW54uu4POE743wYdh4+eGIR68O8121X29m root@nixos"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHRNDnoVLI8Zy9YjOkHQuX6m9f9EzW8W2lYxnoGDjXtM"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIKSf4Qft9nUD2gRDeJVkogYKY7PQvhlnD+kjFKgro3r"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBKlaSFMo6Wcm5oZu3ABjPY4Q+INQBlVwxVktjfz66oI root@n100-04"
    ];
  };

  services.openssh.settings.AcceptEnv = lib.mkDefault [
    "LANG"
    "LC_*"
    "TERM"
    "COLORTERM"
    "LC_TERMINAL"
    "LC_TERMINAL_VERSION"
    "COLORFGBG"
  ];

  # User packages
  home-manager.users.jamesbrink =
    { pkgs, ... }:
    {
      imports =
        lib.optionals
          # Only import Hyprland desktop module on desktop systems (not headless servers)
          (
            config.networking.hostName != "n100-01"
            && config.networking.hostName != "n100-02"
            && config.networking.hostName != "n100-03"
            && config.networking.hostName != "n100-04"
          )
          [
            ../../modules/home-manager/hyprland
          ];

      # Make inputs available to home-manager
      _module.args.inputs = effectiveInputs;

      # Allow unfree packages in home-manager
      nixpkgs.config.allowUnfree = true;

      home.packages =
        with pkgs;
        [
          # Common packages
          atuin
          ffmpeg-full
          gurk-rs
          imagemagick
          nushell
          xonsh
          yt-dlp

          # Linux-specific packages - use nixpkgs llama-cpp with CUDA on GPU hosts
          (
            if
              config.networking.hostName != "n100-01"
              && config.networking.hostName != "n100-02"
              && config.networking.hostName != "n100-03"
              && config.networking.hostName != "n100-04"
            then
              pkgs.llama-cpp.override {
                cudaSupport = true;
                cudaPackages = pkgs.cudaPackages_12_6;
              }
            else
              pkgs.llama-cpp
          )
        ]
        ++ [
          # Desktop applications
          input-leap
          dbeaver-bin
          discord
          drawio
          ferdium
          filezilla
          flameshot
          ghostty
          google-chrome
          insomnia
          unstable.jetbrains.datagrip
          legendary-gl
          lens
          mailspring
          meld
          obsidian
          # whisper-cpp removed - conflicts with llama-cpp (both provide ggml headers)
          unstable.postman
          unstable.signal-desktop
          termius
          goose-cli
          wezterm
          winbox4
          wireshark

          # User-specific Wayland/Hyprland apps
          spotify # Music player (commented out in keybindings)
          # 1password-gui # Password manager (if available)

          # Development tools
          lazydocker # Docker TUI (already in keybindings)

          # System utilities
          btop # System monitor (used in keybindings)
          thunar # File manager (used in keybindings)
          playerctl # Media player control

          # Customization tools
          pywal # Color scheme generator from wallpapers
          nwg-look # GTK theme configuration
          wdisplays # Display configuration GUI
        ];

      # Custom desktop entries (Omarchy-style)
      xdg.desktopEntries = {
        imv = {
          name = "Image Viewer";
          exec = "imv %F";
          icon = "imv";
          type = "Application";
          mimeType = [
            "image/png"
            "image/jpeg"
            "image/jpg"
            "image/gif"
            "image/bmp"
            "image/webp"
            "image/tiff"
            "image/x-xcf"
            "image/x-portable-pixmap"
            "image/x-xbitmap"
          ];
          terminal = false;
          categories = [
            "Graphics"
            "Viewer"
          ];
        };

        mpv = {
          name = "Media Player";
          genericName = "Multimedia player";
          comment = "Play movies and songs";
          exec = "mpv --player-operation-mode=pseudo-gui -- %U";
          icon = "mpv";
          type = "Application";
          terminal = false;
          startupNotify = true;
          categories = [
            "AudioVideo"
            "Audio"
            "Video"
            "Player"
            "TV"
          ];
          mimeType = [
            "application/ogg"
            "audio/aac"
            "audio/mp3"
            "audio/mpeg"
            "audio/wav"
            "video/mp4"
            "video/mpeg"
            "video/x-matroska"
            "video/webm"
          ];
        };

        typora = {
          name = "Typora";
          genericName = "Markdown Editor";
          exec = "typora --enable-wayland-ime %U";
          icon = "typora";
          type = "Application";
          startupNotify = true;
          categories = [
            "Office"
            "WordProcessor"
          ];
          mimeType = [
            "text/markdown"
            "text/x-markdown"
          ];
        };
      };
    };

  # Linux-specific sudo configuration
  security.sudo.extraRules = [
    {
      users = [ "jamesbrink" ];
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];

  # Age configuration
  # Host key first for boot-time decryption, then user key for user-specific secrets
  age.identityPaths = [
    "/etc/ssh/ssh_host_ed25519_key"
    "/home/jamesbrink/.ssh/id_ed25519"
  ];

  age.secrets."aws-config" = {
    file = "${effectiveSecretsPath}/jamesbrink/aws/config.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."aws-credentials" = {
    file = "${effectiveSecretsPath}/jamesbrink/aws/credentials.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."github-token" = {
    file = "${effectiveSecretsPath}/jamesbrink/github-token.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."pypi-key" = {
    file = "${effectiveSecretsPath}/jamesbrink/pypi-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."deadmansnitch-key" = {
    file = "${effectiveSecretsPath}/jamesbrink/deadmansnitch-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."heroku-key" = {
    file = "${effectiveSecretsPath}/jamesbrink/heroku-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."hal9000-kubeconfig" = {
    file = "${effectiveSecretsPath}/jamesbrink/k8s/hal9000-kubeconfig.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."infracost-api-key" = {
    file = "${effectiveSecretsPath}/global/infracost/api-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."claude-primary" = {
    file = "${effectiveSecretsPath}/jamesbrink/claude-primary.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."claude-secondary" = {
    file = "${effectiveSecretsPath}/jamesbrink/claude-secondary.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."claude-quantierra" = {
    file = "${effectiveSecretsPath}/jamesbrink/claude-quantierra.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."claude-quantierra2" = {
    file = "${effectiveSecretsPath}/jamesbrink/claude-quantierra2.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."claude-quantierra-brady" = {
    file = "${effectiveSecretsPath}/jamesbrink/claude-quantierra-brady.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."openrouter-key" = {
    file = "${effectiveSecretsPath}/jamesbrink/openrouter-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."anthropic-key" = {
    file = "${effectiveSecretsPath}/jamesbrink/anthropic-key.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."huggingface-token" = {
    file = "${effectiveSecretsPath}/jamesbrink/huggingface-token.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."cloudflare-token" = {
    file = "${effectiveSecretsPath}/jamesbrink/cloudflare-token.age";
    owner = "jamesbrink";
    group = "users";
    mode = "0600";
  };

  age.secrets."jamesbrink-hashed-password" = {
    file = "${effectiveSecretsPath}/jamesbrink/hashed-password.age";
    owner = "root";
    group = "root";
    mode = "0600";
  };

  # Linux-specific systemd services
  systemd.services.aws-config-setup = {
    description = "Setup AWS configuration files";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      mkdir -p /home/jamesbrink/.aws
      cp ${config.age.secrets."aws-config".path} /home/jamesbrink/.aws/config
      cp ${config.age.secrets."aws-credentials".path} /home/jamesbrink/.aws/credentials
      chmod 600 /home/jamesbrink/.aws/config /home/jamesbrink/.aws/credentials
      chown jamesbrink:users /home/jamesbrink/.aws/config /home/jamesbrink/.aws/credentials
    '';
  };

  system.activationScripts.hal9000Kubeconfig = lib.mkAfter ''
    HAL_URL="https://hal9000.home.urandom.io:6443"
    ${pkgs.coreutils}/bin/install -d -m 700 -o jamesbrink -g users /home/jamesbrink/.kube
    TMP=$(${pkgs.coreutils}/bin/mktemp)
    ${pkgs.gnused}/bin/sed \
      -e "s|https://127.0.0.1:6443|$HAL_URL|g" \
      -e "s|https://localhost:6443|$HAL_URL|g" \
      ${config.age.secrets."hal9000-kubeconfig".path} > "$TMP"
    ${pkgs.coreutils}/bin/install -m 600 -o jamesbrink -g users "$TMP" /home/jamesbrink/.kube/config
    rm "$TMP"
  '';

  systemd.services.github-token-setup = {
    description = "Setup GitHub token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the GitHub token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export GITHUB_TOKEN=\"$(cat ${
        config.age.secrets."github-token".path
      })\"" > /home/jamesbrink/.config/environment.d/github-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/github-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/github-token.sh
    '';
  };

  systemd.services.infracost-token-setup = {
    description = "Setup Infracost API key environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Infracost API key and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export INFRACOST_API_KEY=\"$(cat ${
        config.age.secrets."infracost-api-key".path
      })\"" > /home/jamesbrink/.config/environment.d/infracost-api-key.sh
      chmod 600 /home/jamesbrink/.config/environment.d/infracost-api-key.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/infracost-api-key.sh
    '';
  };

  systemd.services.pypi-token-setup = {
    description = "Setup PyPI token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the PyPI token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      TOKEN="$(cat ${config.age.secrets."pypi-key".path})"
      {
        echo "export PYPI_TOKEN=\"$TOKEN\""
        echo "export PYPI_API_TOKEN=\"$TOKEN\""
        echo "export UV_PUBLISH_TOKEN=\"$TOKEN\""
        echo "export UV_PUBLISH_USERNAME=\"jamesbrink\""
        echo "export POETRY_PYPI_TOKEN_PYPI=\"$TOKEN\""
        echo "export TWINE_USERNAME=\"__token__\""
        echo "export TWINE_PASSWORD=\"$TOKEN\""
      } > /home/jamesbrink/.config/environment.d/pypi-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/pypi-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/pypi-token.sh
    '';
  };

  systemd.services.deadmansnitch-token-setup = {
    description = "Setup Dead Man's Snitch API key environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Dead Man's Snitch API key and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export DEADMANSNITCH_API_KEY=\"$(cat ${
        config.age.secrets."deadmansnitch-key".path
      })\"" > /home/jamesbrink/.config/environment.d/deadmansnitch-api-key.sh
      chmod 600 /home/jamesbrink/.config/environment.d/deadmansnitch-api-key.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/deadmansnitch-api-key.sh
    '';
  };

  systemd.services.claude-primary-token-setup = {
    description = "Setup Claude primary OAuth token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Claude primary token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export CLAUDE_CODE_OAUTH_TOKEN_PRIMARY=\"$(cat ${
        config.age.secrets."claude-primary".path
      })\"" > /home/jamesbrink/.config/environment.d/claude-primary-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/claude-primary-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/claude-primary-token.sh
    '';
  };

  systemd.services.claude-secondary-token-setup = {
    description = "Setup Claude secondary OAuth token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Claude secondary token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export CLAUDE_CODE_OAUTH_TOKEN_SECONDARY=\"$(cat ${
        config.age.secrets."claude-secondary".path
      })\"" > /home/jamesbrink/.config/environment.d/claude-secondary-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/claude-secondary-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/claude-secondary-token.sh
    '';
  };

  systemd.services.claude-quantierra-token-setup = {
    description = "Setup Claude Quantierra OAuth token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Claude Quantierra token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA=\"$(cat ${
        config.age.secrets."claude-quantierra".path
      })\"" > /home/jamesbrink/.config/environment.d/claude-quantierra-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/claude-quantierra-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/claude-quantierra-token.sh
    '';
  };

  systemd.services.claude-quantierra2-token-setup = {
    description = "Setup Claude Quantierra 2 OAuth token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Claude Quantierra 2 token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA2=\"$(cat ${
        config.age.secrets."claude-quantierra2".path
      })\"" > /home/jamesbrink/.config/environment.d/claude-quantierra2-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/claude-quantierra2-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/claude-quantierra2-token.sh
    '';
  };

  systemd.services.claude-quantierra-brady-token-setup = {
    description = "Setup Claude Quantierra Brady OAuth token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Claude Quantierra 2 token and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export CLAUDE_CODE_OAUTH_TOKEN_QUANTIERRA_BRADY=\"$(cat ${
        config.age.secrets."claude-quantierra-brady".path
      })\"" > /home/jamesbrink/.config/environment.d/claude-quantierra-brady-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/claude-quantierra-brady-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/claude-quantierra-brady-token.sh
    '';
  };

  systemd.services.openrouter-key-setup = {
    description = "Setup OpenRouter API key environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the OpenRouter API key and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export OPENROUTER_API_KEY=\"$(cat ${
        config.age.secrets."openrouter-key".path
      })\"" > /home/jamesbrink/.config/environment.d/openrouter-key.sh
      chmod 600 /home/jamesbrink/.config/environment.d/openrouter-key.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/openrouter-key.sh
    '';
  };

  systemd.services.cloudflare-token-setup = {
    description = "Setup Cloudflare API token environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      mkdir -p /home/jamesbrink/.config/environment.d
      TOKEN="$(cat ${config.age.secrets."cloudflare-token".path})"
      {
        echo "export CLOUDFLARE_API_TOKEN=\"$TOKEN\""
        echo "export CF_API_TOKEN=\"$TOKEN\""
      } > /home/jamesbrink/.config/environment.d/cloudflare-token.sh
      chmod 600 /home/jamesbrink/.config/environment.d/cloudflare-token.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/cloudflare-token.sh
    '';
  };

  systemd.services.anthropic-key-setup = {
    description = "Setup Anthropic API key environment";
    wantedBy = [ "multi-user.target" ];
    after = [ "agenix.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "jamesbrink";
    };
    script = ''
      # Read the Anthropic API key and create a shell source file
      mkdir -p /home/jamesbrink/.config/environment.d
      echo "export ANTHROPIC_API_KEY=\"$(cat ${
        config.age.secrets."anthropic-key".path
      })\"" > /home/jamesbrink/.config/environment.d/anthropic-key.sh
      chmod 600 /home/jamesbrink/.config/environment.d/anthropic-key.sh
      chown jamesbrink:users /home/jamesbrink/.config/environment.d/anthropic-key.sh
    '';
  };

  # Enable Ghostty terminfo support
  programs.ghostty-terminfo.enable = true;
}
