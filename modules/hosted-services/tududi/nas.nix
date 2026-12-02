{
  config,
  lib,
  ...
}:
let
  domain = "tudu.bepis.lol";
  # Must match the application slug and redirect URI in ./blueprint.yaml.
  oidcSlug = "authentik";
  oidcIssuer = "https://auth.bepis.lol/application/o/tududi/";
  portKey = "tududi";

  dataRoot = "/var/lib/tududi";
  uploads = "${dataRoot}/uploads";
  backups = "${dataRoot}/backups";

  # The image's entrypoint chowns /app/uploads and /app/backups to PUID:PGID
  # and drops privileges to it. A fixed, otherwise unused id keeps the host
  # directories owned by a dedicated account instead of a random container uid.
  uid = 30100;
  gid = 30100;

  dbName = "tududi";
  dbUser = "tududi";

  secretNames = [
    "tududi/session-secret"
    "tududi/encryption-key"
    "tududi/admin-password"
    "tududi/oidc-client-secret"
  ];
in
{
  custom.ports.requests = [ { key = portKey; } ];

  hostedServices = [
    {
      inherit domain;
      tailnet = true;
      upstreamHost = "127.0.0.1";
      upstreamPort = toString config.custom.ports.assigned.${portKey};
    }
  ];

  users.users.tududi = {
    inherit uid;
    group = "tududi";
    isSystemUser = true;
    home = dataRoot;
  };
  users.groups.tududi = {
    inherit gid;
  };

  systemd.tmpfiles.rules = [
    "d ${dataRoot} 0750 tududi tududi - -"
    "d ${uploads} 0770 tududi tududi - -"
    "d ${backups} 0770 tududi tududi - -"
  ];

  # Shared host PostgreSQL. The container uses host networking and connects
  # over loopback, which this host's pg_hba already trusts. pg_trgm must be
  # created by a superuser: the app runs `CREATE EXTENSION IF NOT EXISTS
  # pg_trgm` at start, which is then a no-op instead of a permission error.
  services.postgresql = {
    enable = true;
    ensureDatabases = [ dbName ];
    ensureUsers = [
      {
        name = dbUser;
        ensureDBOwnership = true;
      }
    ];
  };

  sops.secrets = lib.genAttrs secretNames (name: {
    sopsFile = lib.custom.sopsFileForModule __curPos.file;
    mode = "0400";
    restartUnits = lib.optional (name == "tududi/oidc-client-secret") "authentik-worker.service";
  });

  # The Authentik blueprint reads the same client secret from a credential.
  systemd.services.authentik-worker.serviceConfig.LoadCredential = [
    "tududi-secret:${config.sops.secrets."tududi/oidc-client-secret".path}"
  ];

  sops.templates."tududi.env" = {
    mode = "0400";
    restartUnits = [ "podman-tududi.service" ];
    content = ''
      TUDUDI_SESSION_SECRET=${config.sops.placeholder."tududi/session-secret"}
      TUDUDI_ENCRYPTION_KEY=${config.sops.placeholder."tududi/encryption-key"}
      ENCRYPTION_KEY=${config.sops.placeholder."tududi/encryption-key"}
      TUDUDI_USER_PASSWORD=${config.sops.placeholder."tududi/admin-password"}
      OIDC_CLIENT_SECRET=${config.sops.placeholder."tududi/oidc-client-secret"}
    '';
  };

  systemd.services.tududi-db-extensions = {
    description = "Create PostgreSQL extensions for tududi";
    requires = [ "postgresql-setup.service" ];
    after = [ "postgresql-setup.service" ];
    path = [ config.services.postgresql.finalPackage ];
    environment.PGPORT = toString config.services.postgresql.settings.port;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      Group = "postgres";
    };
    script = "psql -d ${dbName} -v ON_ERROR_STOP=1 -tAc 'CREATE EXTENSION IF NOT EXISTS pg_trgm'";
  };

  systemd.services.podman-tududi = {
    after = [ "tududi-db-extensions.service" ];
    requires = [ "tududi-db-extensions.service" ];
  };

  virtualisation.podman.enable = true;

  virtualisation.oci-containers.containers.tududi = {
    # tududi 2.1.6, pinned to the upstream multi-architecture manifest.
    image = "docker.io/chrisvel/tududi:2.1.6@sha256:45bfc09171664b21d7f62f15a1260214c258f980e2e32b785e506618178200c8";
    pull = "missing";
    autoStart = true;
    # Host networking reaches the host PostgreSQL on loopback; HOST keeps the
    # app itself off every other interface.
    extraOptions = [ "--network=host" ];
    environmentFiles = [ config.sops.templates."tududi.env".path ];
    environment = {
      HOST = "127.0.0.1";
      PORT = toString config.custom.ports.assigned.${portKey};
      PUID = toString uid;
      PGID = toString gid;

      DATABASE_URL = "postgres://${dbUser}@127.0.0.1:5432/${dbName}";

      BASE_URL = "https://${domain}";
      TUDUDI_ALLOWED_ORIGINS = "https://${domain}";
      # nginx on this host is the single proxy hop.
      TUDUDI_TRUST_PROXY = "loopback";
      UPGRADE_INSECURE_REQUESTS = "true";

      TUDUDI_USER_EMAIL = config.hostSpec.email;

      # Sign in through Authentik. The blueprint restricts the application
      # to beau and asserts a verified email. On first SSO login tududi links
      # the identity to the existing account with the same email (the admin
      # created above); that linking is part of auto-provisioning, so it must
      # stay on. Only beau can reach this provider, so no one else is created.
      OIDC_ENABLED = "true";
      OIDC_PROVIDER_NAME = "Authentik";
      OIDC_PROVIDER_SLUG = oidcSlug;
      OIDC_ISSUER_URL = oidcIssuer;
      OIDC_CLIENT_ID = "nas-tududi";
      OIDC_SCOPE = "openid profile email";
      OIDC_AUTO_PROVISION = "true";

      # CalDAV is always on in 2.x; this serves one calendar per project.
      CALDAV_PROJECTS_AS_CALENDARS = "true";

      TELEGRAM_ENABLED = "false";
      ENABLE_EMAIL = "false";
      SWAGGER_ENABLED = "true";
      PROJECT_TEMPLATES_ENABLED = "false";
    };
    volumes = [
      "${uploads}:/app/uploads"
      "${backups}:/app/backups"
    ];
  };
}
