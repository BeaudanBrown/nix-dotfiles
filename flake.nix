{
  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      ...
    }@inputs:
    # TODO: Somewhere there is a sops thing making .config
    let
      inherit (self) outputs;
      # ========== Extend lib with lib.custom ==========
      # NOTE: This approach allows lib.custom to propagate into hm
      # see: https://github.com/nix-community/home-manager/pull/3454
      lib = nixpkgs.lib.extend (
        self: super: {
          custom = import ./lib {
            inherit (nixpkgs) lib;
            inherit inputs;
          };
        }
      );
    in
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        fleetInstaller = pkgs.callPackage ./packages/fleet-installer { };
      in
      {
        formatter = nixpkgs.legacyPackages.${system}.nixfmt-rfc-style;
        legacyPackages.kindle = pkgs.pkgsCross.armv7l-hf-multiplatform;
        packages = {
          disko = inputs.disko.packages.${system}.disko;
          fleet-installer = fleetInstaller;
          generate-host-imports = pkgs.callPackage ./scripts/generate-host-imports.nix { };
          oneplus-uboot-bootimg =
            pkgs.pkgsCross.aarch64-multiplatform.callPackage
              ./hosts/oneplus/oneplus-fajita/packages/uboot-bootimg.nix
              { };
          pi-web-access = pkgs.callPackage ./packages/pi-web-access.nix { };
          ticket = pkgs.callPackage ./packages/ticket.nix { };
        };
        checks = (import ./lib/checks.nix { inherit inputs system pkgs; }) // {
          fleet-installer = fleetInstaller;
        };
        devShells.default = pkgs.mkShell {
          inherit (self.checks.${system}.pre-commit-check) shellHook;
          packages = with pkgs; [
            age
            go
            gopls
            gotools
            jq
            OVMF
            python3Packages.pexpect
            qemu
            sops
          ];
        };
      }
    )
    // {
      nixosConfigurations =
        builtins.readDir ./hosts
        |> builtins.attrNames
        |> map (host: {
          name = host;
          value = nixpkgs.lib.nixosSystem {
            specialArgs = inputs // {
              inherit
                inputs
                outputs
                lib
                host
                ;
            };
            modules = [ ./hosts/${host} ];
          };
        })
        |> builtins.listToAttrs;
    };

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org/"
      "https://cache.numtide.com"
      "https://digitallyinduced.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      "digitallyinduced.cachix.org-1:y+wQvrnxQ+PdEsCt91rmvv39qRCYzEgGQaldK26hCKE="
    ];
  };

  inputs = {
    agent-workshop.url = "github:BeaudanBrown/agent-workshop";

    # SecretSpec trial package; DSH itself comes from nix-ai-tools.
    agent-tools-nixpkgs.url = "github:NixOS/nixpkgs/623ef1c827745a0d653f72992ac1e222e81ebb2a";

    # Local committed pin until explicitly authorized publication; no mutable path.
    # See specs/agent-sandbox-trial.md before consuming on another machine.
    agent-sandbox.url = "git+file:///home/beau/documents/projects/agent-sandbox-hs?rev=589dc772e3d3119709e1d93f1464bc066f1b0f65";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    nixpkgsUnstable.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Keep the OnePlus kernel pinned to the known-good build while allowing
    # the rest of the system inputs to move forward.
    nixpkgs-oneplus-kernel.url = "github:NixOS/nixpkgs/2343bbb58f99267223bc2aac4fc9ea301a155a16";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixvim = {
      url = "github:nix-community/nixvim/nixos-26.11";
    };

    stylix = {
      url = "github:danth/stylix/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sopsSecrets = {
      url = "git+ssh://git@github.com/BeaudanBrown/sops-secrets.git?shallow=1";
      flake = false;
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    pre-commit-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    nixos-hardware.url = "github:NixOS/nixos-hardware/master";

    systems.url = "github:nix-systems/default";

    flake-utils.url = "github:numtide/flake-utils";

    # Non-blocking direnv shell hook (trial; see specs/devenv-integration-research.md).
    direnv-instant = {
      url = "github:Mic92/direnv-instant";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-ai-tools = {
      url = "github:numtide/llm-agents.nix";
      # inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    # Pi extension loaded directly from the pinned store source by the T3 service.
    pi-claude-code = {
      url = "github:earendil-works/pi-claude-code";
      flake = false;
    };

    llama-cpp = {
      url = "github:ggml-org/llama.cpp";
      inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    # audio.cpp music server, run by Grill's llama-swap; see specs/audio-grill.md.
    audio-cpp = {
      url = "github:0xShug0/audio.cpp/v0.9.9";
      inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    # Strata MoE inference engine (Grill's Qwen4 model, served behind
    # llama-swap). Pinned to a release tag; see specs/strata-grill.md.
    strata = {
      url = "github:Niko1221/Strata/v0.2.29";
      flake = false;
    };

    authentik-nix = {
      # Step 2 of the authentik upgrade: 2026.5.6 -> 2026.8.7. authentik must be
      # upgraded one major version at a time, so keep this pinned to a version
      # tag and advance it deliberately through each major release.
      url = "github:nix-community/authentik-nix/version/2026.8.7";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    copyparty = {
      url = "github:9001/copyparty";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    art-domain = {
      url = "github:apitchford/lit";
      inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    joan-flash = {
      url = "github:BeaudanBrown/joan-tracker";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    complix.url = "github:BeaudanBrown/complix";

    openclaw = {
      url = "github:openclaw/nix-openclaw";
      inputs.nixpkgs.follows = "nixpkgsUnstable";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    invoice-ai = {
      url = "github:BeaudanBrown/invoice-ai";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    pi-harness = {
      # Unpatched Pi 1.5.2; operator !open targets only an existing room's saved session.
      url = "github:BeaudanBrown/pi-harness/71b029db6e4bbccfc8f69d5e5ef518db7fefc1dc";
      # Keep the harness's tested Pi pin independent of the host tools bundle.
    };

    sdm845-linux = {
      url = "git+https://codeberg.org/sdm845/linux.git?ref=refs/heads/sdm845-next&shallow=1";
      #url = "git+file:///home/beau/documents/projects/oneplus/nixos-sdm845/sdm845-linux";
      flake = false;
    };

    sdm845-linux-oneplus-kernel = {
      url = "git+https://codeberg.org/sdm845/linux.git?rev=77ae339cc73c48bc37efbcb7b64d4e7cd0b158ae&shallow=1";
      flake = false;
    };
  };
}
