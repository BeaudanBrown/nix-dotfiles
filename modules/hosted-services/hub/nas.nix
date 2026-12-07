{ config, ... }:
let
  # The agent-workshop hub: every web app (Spoiler Guard, ...) behind passkey
  # accounts. Public, invite-only. Passkeys are bound to this domain:
  # changing it later orphans every account's passkeys.
  domain = "tools.bepis.lol";
  portKey = "hub";
in
{
  custom.ports.requests = [ { key = portKey; } ];

  hostedServices = [
    {
      inherit domain;
      upstreamPort = toString config.custom.ports.assigned.${portKey};
      # Hyperbole serves every page and action over a WebSocket.
      webSockets = true;
    }
  ];

  # The first start prints the admin's sign-up link to the journal:
  #   journalctl -u hub | grep invite
  # Later invites and recovery: `sudo hub-admin invite`, `hub-admin --help`.
  services.hub = {
    enable = true;
    url = "https://${domain}";
    port = config.custom.ports.assigned.${portKey};
  };
}
