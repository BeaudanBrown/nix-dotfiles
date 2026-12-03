{ config, lib, ... }:
let
  builderSshKey = config.sops.secrets."ssh/${config.networking.hostName}/priv".path;

  allBuildMachines = [
    {
      hostName = "nas-builder";
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      sshUser = "beau";
      sshKey = builderSshKey;
      protocol = "ssh-ng";
      maxJobs = 8;
      speedFactor = 2;
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
      mandatoryFeatures = [ ];
    }
  ];

  buildMachines =
    allBuildMachines
    |> builtins.filter (builder: builder.hostName != "${config.hostSpec.hostName}-builder");
in
{
  nix = {
    settings = {
      builders-use-substitutes = true;
    };

    inherit buildMachines;
    distributedBuilds = buildMachines != [ ];
  };

  # The nix daemon connects as root with BatchMode, so the host key must be
  # known system-wide; ssh looks it up under the aliased HostName.
  programs.ssh.knownHosts.nas = {
    hostNames = [
      "nas"
      "nas.lan"
    ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSch+BJ/RItQ+mCb+2ujuMXCvI6ZhEPmTbfKg14dJ8f";
  };

  programs.ssh.extraConfig = lib.mkAfter ''
    Host nas-builder
      HostName nas
      ConnectTimeout 5
      BatchMode yes
  '';
}
