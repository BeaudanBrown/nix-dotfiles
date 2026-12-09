{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = "matrix.bepis.lol";
  userId = "@${config.hostSpec.username}:${domain}";
  synapsePortKey = "matrix-synapse";
  whatsappPort = 29318;
  signalPort = 29328;
  facebookPort = 29321;
in
{
  custom.ports.requests = [ { key = synapsePortKey; } ];

  custom.ports.reserved = [
    whatsappPort
    signalPort
    facebookPort
  ];

  hostedServices = [
    {
      inherit domain;
      upstreamHost = "127.0.0.1";
      upstreamPort = toString config.custom.ports.assigned.${synapsePortKey};
      webSockets = true;
    }
  ];

  # nixpkgs marks pysaml2 7.5.4 broken against xmlschema >= 4.2 (26.11 ships
  # 4.3.1; IdentityPython/pysaml2#947): its schema validator tests fail with
  # "block access to out of sandbox file". This host sets allowBroken, so the
  # build proceeds and fails in the test phase, taking down everything that
  # depends on it, including matrix-synapse. SAML is not configured for
  # Synapse, so skip pysaml2's tests.
  nixpkgs.overlays = [
    (_final: prev: {
      pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
        (_pyFinal: pyPrev: {
          pysaml2 = pyPrev.pysaml2.overridePythonAttrs { doCheck = false; };
        })
      ];
    })
  ];

  services.matrix-synapse = {
    enable = true;
    extraConfigFiles = [ config.sops.secrets."matrix/synapse-extra-config".path ];
    settings = {
      server_name = domain;
      public_baseurl = "https://${domain}/";
      report_stats = false;
      enable_registration = false;

      # Auto-join room and DM invites from this homeserver only.
      auto_accept_invites = {
        enabled = true;
        only_from_local_users = true;
        only_for_direct_messages = false;
      };

      # Allow concurrent agent updates and room provisioning without removing
      # throttling. Keep authentication and other rate limits at their defaults.
      rc_message = {
        per_second = 5;
        burst_count = 100;
      };
      rc_joins.local = {
        per_second = 1;
        burst_count = 30;
      };
      rc_invites = {
        per_room = {
          per_second = 1;
          burst_count = 30;
        };
        per_issuer = {
          per_second = 2;
          burst_count = 50;
        };
        per_user = {
          per_second = 1;
          burst_count = 30;
        };
      };
      experimental_features = {
        msc3202_transaction_extensions = true;
        msc2409_to_device_messages_enabled = true;
      };
      max_upload_size = "100M";
      presence.enabled = true;
      url_preview_enabled = true;
      listeners = [
        {
          port = config.custom.ports.assigned.${synapsePortKey};
          bind_addresses = [ "127.0.0.1" ];
          type = "http";
          tls = false;
          x_forwarded = true;
          resources = [
            {
              names = [ "client" ];
              compress = true;
            }
            {
              names = [ "federation" ];
              compress = false;
            }
          ];
        }
      ];
      database = {
        name = "psycopg2";
        args = {
          database = "matrix-synapse";
          user = "matrix-synapse";
          host = "/run/postgresql";
        };
      };
    };
  };

  # Read-only phase-one inspection; this does not enable an AI chat listener.
  # systemd copies private runtime YAML without exposing secrets in the store.
  services.pi-harness.bridgeChat.preflight = {
    enable = true;
    ownerUserId = userId;
    bridges = {
      whatsapp = {
        endpoint = "http://127.0.0.1:${toString whatsappPort}";
        credentialFile = "/var/lib/mautrix-whatsapp/config.yaml";
        serviceUnit = "mautrix-whatsapp.service";
      };
      signal = {
        endpoint = "http://127.0.0.1:${toString signalPort}";
        credentialFile = "/var/lib/mautrix-signal/config.yaml";
        serviceUnit = "mautrix-signal.service";
      };
      facebook = {
        endpoint = "http://127.0.0.1:${toString facebookPort}";
        credentialFile = "/var/lib/mautrix-meta-facebook/config.yaml";
        serviceUnit = "mautrix-meta-facebook.service";
      };
    };
  };

  # Owner approved the dedicated account session; initial testing is Note to Self only.
  # Uses the existing NAS Pi login; only the Matrix token is a new secret.
  services.pi-harness.bridgeChat.assistant = {
    enable = true;
    homeserver = "https://${domain}";
    ownerUserId = userId;
    matrixTokenFile = config.sops.secrets."pi-chat/matrix-token".path;
    # Narrow first-invitation acceptance; no device/account-action protocol.
    # The existing isolated transport keeps the operator token, independently
    # of model work. No notification changes or automatic rejoin after departure.
    trustedBridgeBots = {
      grill = "@pi-grill:matrix.bepis.lol";
      nas = "@pi-nas:matrix.bepis.lol";
    };
    modelUser = config.hostSpec.username;
    piAgentDirectory = "${config.hostSpec.home}/.pi/agent";
    roomIds = [ "!XljGtOqHxkwHiILSto:matrix.bepis.lol" ];
    allJoinedRooms = false;
    # Add only independently verified owner puppet MXIDs if remote echoes need them.
    remoteOwnerUserIds = [ ];
    model = "gpt-5.6-terra";
  };

  services.mautrix-whatsapp = {
    enable = true;
    registerToSynapse = true;
    environmentFile = config.sops.secrets."matrix/mautrix-whatsapp-env".path;
    settings = {
      homeserver = {
        address = "http://127.0.0.1:${toString config.custom.ports.assigned.${synapsePortKey}}";
        domain = domain;
      };
      appservice = {
        hostname = "127.0.0.1";
        port = whatsappPort;
      };
      database = {
        type = "postgres";
        uri = "postgresql:///mautrix-whatsapp?host=/run/postgresql";
      };
      network.history_sync.request_full_sync = false;
      bridge = {
        permissions.${userId} = "admin";
        # Personal puppeting only: do not let Matrix users relay through this
        # WhatsApp account. The module's wildcard relay permission is inert.
        relay.enabled = false;
      };
      encryption = {
        # Keep bridge rooms unencrypted until MSC4350 lands in mautrix/Synapse.
        # https://github.com/mautrix/go/pull/512
        # https://github.com/matrix-org/matrix-spec-proposals/pull/4350
        allow = false;
        default = false;
        require = false;
        appservice = false;
        msc4190 = false;
      };
      provisioning.shared_secret = "$MAUTRIX_WHATSAPP_PROVISIONING_SHARED_SECRET";
    };
  };

  services.mautrix-signal = {
    # Signal now requires encrypted uploadLength (upstream #703). Keep the
    # stable libsignal/dependency set until nixpkgs carries the fix itself.
    # A source guard avoids double-patching future packages; unknown source
    # layouts deliberately fail the build instead of silently losing the fix.
    package = pkgs.mautrix-signal.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        attachmentSource=pkg/signalmeow/attachments.go
        if grep -Fq 'attributesPath := fmt.Sprintf("/v4/attachments/form/upload?uploadLength=%d", len(encryptedWithMAC))' "$attachmentSource"; then
          echo "Signal uploadLength fix already present; skipping backport"
        elif grep -Fq 'attributesPath := "/v4/attachments/form/upload"' "$attachmentSource"; then
          patch -p1 < ${
            pkgs.fetchurl {
              url = "https://github.com/mautrix/signal/commit/e2e994f99f8dfffe5ad1cc88a2d36449639a609e.patch";
              sha256 = "cf938f4c3737a6cf2414e1c1f9d7944b22d1dbe924746bcf6fa771e74ff5f421";
            }
          }
          grep -Fq 'attributesPath := fmt.Sprintf("/v4/attachments/form/upload?uploadLength=%d", len(encryptedWithMAC))' "$attachmentSource"
        else
          echo "Review mautrix-signal uploadLength backport: unrecognized attachment source" >&2
          exit 1
        fi
      '';
    });
    enable = true;
    registerToSynapse = true;
    environmentFile = config.sops.secrets."matrix/mautrix-signal-env".path;
    settings = {
      homeserver = {
        address = "http://127.0.0.1:${toString config.custom.ports.assigned.${synapsePortKey}}";
        domain = domain;
      };
      appservice = {
        hostname = "127.0.0.1";
        port = signalPort;
      };
      database = {
        type = "postgres";
        uri = "postgresql:///mautrix-signal?host=/run/postgresql";
      };
      bridge = {
        permissions = {
          "*" = "relay";
          ${domain} = "relay";
          ${userId} = "admin";
        };
      };
      encryption = {
        # Keep bridge rooms unencrypted until MSC4350 lands in mautrix/Synapse.
        # https://github.com/mautrix/go/pull/512
        # https://github.com/matrix-org/matrix-spec-proposals/pull/4350
        allow = false;
        default = false;
        require = false;
        appservice = false;
        msc4190 = false;
        pickle_key = "$MAUTRIX_SIGNAL_PICKLE_KEY";
      };
      provisioning.shared_secret = "$MAUTRIX_SIGNAL_PROVISIONING_SHARED_SECRET";
    };
  };

  # Pin the Messenger MAC verification fix (libsignal 0.2.3) until the
  # locked nixpkgs ships this release: https://github.com/NixOS/nixpkgs/pull/589344
  services.mautrix-meta.package = pkgs.mautrix-meta.overrideAttrs (_: rec {
    version = "26.11";
    tag = "v0.2611.0";
    src = pkgs.fetchFromGitHub {
      owner = "mautrix";
      repo = "meta";
      inherit tag;
      hash = "sha256-cyA8zi+jrOC6SCRXSb2RNmqpZkpVzXShrHnCCoxPwJs=";
    };
    vendorHash = "sha256-sootqoQ0F6TjYnWYbXws2Nu6puCTA31oEtBN8F7lkQ8=";
    ldflags = [
      "-s"
      "-w"
      "-X"
      "main.Tag=${tag}"
    ];
  });

  services.mautrix-meta.instances.facebook = {
    enable = true;
    environmentFile = config.sops.secrets."matrix/mautrix-facebook-env".path;
    settings = {
      homeserver = {
        address = "http://127.0.0.1:${toString config.custom.ports.assigned.${synapsePortKey}}";
        domain = domain;
      };
      appservice = {
        hostname = "127.0.0.1";
        port = facebookPort;
        address = "http://127.0.0.1:${toString facebookPort}";
        bot.username = "facebookbot";
      };
      network.mode = "facebook";
      database = {
        type = "postgres";
        uri = "postgresql:///mautrix-meta-facebook?host=/run/postgresql";
      };
      bridge.permissions = {
        ${userId} = "admin";
      };
      encryption = {
        allow = false;
        default = false;
        require = false;
        appservice = false;
        msc4190 = false;
        pickle_key = "$MAUTRIX_FACEBOOK_PICKLE_KEY";
      };
    };
  };

  systemd.services = {
    # The transport validates its Matrix identity on startup. Wait for the local
    # homeserver's readiness notification and its HTTPS proxy after a rebuild.
    pi-chat-transport = {
      after = [
        "matrix-synapse.service"
        "nginx.service"
      ];
      wants = [
        "matrix-synapse.service"
        "nginx.service"
      ];
    };

    # Synapse requires appservice registrations while parsing its config, but
    # the upstream bridge unit normally generates this file in preStart after
    # Synapse. Bootstrap it first to avoid a first-deployment dependency cycle.
    mautrix-whatsapp-registration = {
      description = "Generate the mautrix-whatsapp appservice registration";
      before = [ "matrix-synapse.service" ];
      serviceConfig = {
        Type = "oneshot";
        User = "mautrix-whatsapp";
        Group = "mautrix-whatsapp";
        EnvironmentFile = config.sops.secrets."matrix/mautrix-whatsapp-env".path;
        StateDirectory = "mautrix-whatsapp";
        WorkingDirectory = "/var/lib/mautrix-whatsapp";
        RemainAfterExit = true;
        UMask = 27;
      };
      script = config.systemd.services.mautrix-whatsapp.preStart;
      restartTriggers = config.systemd.services.mautrix-whatsapp.restartTriggers;
    };
    matrix-synapse-db-init = {
      description = "Create Synapse PostgreSQL database with C collation";
      requires = [ "postgresql-setup.service" ];
      after = [ "postgresql-setup.service" ];
      before = [ "matrix-synapse.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        User = "postgres";
        Group = "postgres";
        RemainAfterExit = true;
      };
      script = ''
        set -eu
        psql=${config.services.postgresql.package}/bin/psql
        createdb=${config.services.postgresql.package}/bin/createdb
        dropdb=${config.services.postgresql.package}/bin/dropdb

        create_synapse_db() {
          $createdb --owner=matrix-synapse --encoding=UTF8 --locale=C --template=template0 matrix-synapse
        }

        db_exists="$($psql -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname = 'matrix-synapse'")"
        if [ "$db_exists" != "1" ]; then
          create_synapse_db
        fi

        collation="$($psql -d postgres -tAc "SELECT datcollate FROM pg_database WHERE datname = 'matrix-synapse'")"
        if [ "$collation" != "C" ]; then
          object_count="$($psql -d matrix-synapse -tAc "
            SELECT count(*)
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname NOT IN ('pg_catalog', 'information_schema')
              AND c.relkind IN ('r', 'p', 'v', 'm', 'S', 'f')
          ")"

          if [ "$object_count" = "0" ]; then
            echo "Recreating empty matrix-synapse database with C collation."
            $dropdb matrix-synapse
            create_synapse_db
          else
            echo "matrix-synapse database has collation '$collation', but Synapse requires 'C'." >&2
            echo "It contains $object_count objects, so refusing to recreate it automatically." >&2
            echo "Migrate it manually or back it up, drop it, and rerun activation." >&2
            exit 1
          fi
        fi
      '';
    };
    matrix-synapse = {
      requires = [ "matrix-synapse-db-init.service" ];
      wants = [ "mautrix-whatsapp-registration.service" ];
      after = [
        "matrix-synapse-db-init.service"
        "mautrix-whatsapp-registration.service"
      ];
    };
    mautrix-whatsapp = {
      requires = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
      after = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
    };
    mautrix-signal = {
      requires = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
      after = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
    };
    mautrix-meta-facebook = {
      requires = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
      after = [
        "postgresql-setup.service"
        "matrix-synapse.service"
      ];
    };
  };

  services.postgresql = {
    enable = true;
    ensureDatabases = [
      "mautrix-whatsapp"
      "mautrix-signal"
      "mautrix-meta-facebook"
    ];
    ensureUsers = [
      { name = "matrix-synapse"; }
      {
        name = "mautrix-whatsapp";
        ensureDBOwnership = true;
      }
      {
        name = "mautrix-signal";
        ensureDBOwnership = true;
      }
      {
        name = "mautrix-meta-facebook";
        ensureDBOwnership = true;
      }
    ];
    authentication = ''
      local all all trust
      host all all 127.0.0.1/32 trust
      host all all ::1/128 trust
    '';
  };

  sops.secrets."pi-chat/matrix-token" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "root";
    group = "root";
    mode = "0400";
    restartUnits = [ "pi-chat-transport.service" ];
  };

  sops.secrets."matrix/synapse-extra-config" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "matrix-synapse";
    group = "matrix-synapse";
    mode = "0400";
    # Populate with YAML, for example:
    # registration_shared_secret: "<random-secret-for-register_new_matrix_user>"
  };

  sops.secrets."matrix/mautrix-whatsapp-env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "mautrix-whatsapp";
    group = "mautrix-whatsapp";
    mode = "0400";
    restartUnits = [ "mautrix-whatsapp.service" ];
    # Populate as an env file containing:
    # MAUTRIX_WHATSAPP_PROVISIONING_SHARED_SECRET=<random-stable-secret>
    # Appservice tokens and the linked-device session are generated separately.
  };

  sops.secrets."matrix/mautrix-signal-env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "mautrix-signal";
    group = "mautrix-signal";
    mode = "0400";
    # Populate as an env file:
    # MAUTRIX_SIGNAL_PICKLE_KEY=<random-stable-secret>
    # MAUTRIX_SIGNAL_PROVISIONING_SHARED_SECRET=<random-stable-secret-or-disable>
    # Optional double puppeting:
    # MAUTRIX_SIGNAL_BRIDGE_LOGIN_SHARED_SECRET=<random-stable-secret>
  };

  sops.secrets."matrix/mautrix-facebook-env" = {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    owner = "mautrix-meta-facebook";
    group = "mautrix-meta";
    mode = "0400";
    # Populate as an env file:
    # MAUTRIX_FACEBOOK_PICKLE_KEY=<random-stable-secret>
    # Appservice tokens are generated into /var/lib/mautrix-meta-facebook/meta-registration.yaml.
  };

  # Slack first-pass note: nixpkgs packages pkgs.mautrix-slack, but your current
  # channel has no services.mautrix-slack module. Add it in a follow-up with a
  # small systemd wrapper/registration service.
}
