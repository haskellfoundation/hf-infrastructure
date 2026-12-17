# Make a service out of hackage-mirror-tool. It doesn't have a loop built
# in, which means we get to control it with systemd (which I appreciate).
{ lib, config, ... }:
let
  cfg = config.services.hackage-mirror;
  name = "hackage-mirror";
in {
  options.services.hackage-mirror = {
    enable = lib.mkEnableOption "Hackage mirror updater";

    uid = lib.mkOption {
      type = lib.types.int;
      default = 1004;
      description = "UID for the hackage-mirror user";
    };

    package = lib.mkOption {
      type = lib.types.package;
      description = "The hackage-mirror-tool package";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = {
      "${name}/access_key_fpco" = {};
      "${name}/secret_fpco" = {};
      "${name}/access_key_r2" = {};
      "${name}/secret_r2" = {};
      "${name}/r2_endpoint" = {
        key = "stackage-server/r2_endpoint";
      };
    };
    users.groups.${name} = {
      gid = cfg.uid;
    };
    users.users.${name} = {
      uid = cfg.uid;
      isNormalUser = true;
      group = name;
      home = "/home/${name}";
      createHome = true;
    };
    systemd.services.${name} = {
      description = "Stackage Hackage mirror updater";
      # See Note [Timer jobs and switches] (stackage-server.nix)
      restartIfChanged = false;
      serviceConfig = {
        User = name;
        LoadCredential = "creds:/run/secrets/${name}";
        Type = "oneshot";
        WorkingDirectory = "~";
      };
      script = ''
        echo "OLD BUCKET"

        export S3_ACCESS_KEY="$(< "$CREDENTIALS_DIRECTORY/creds_access_key_fpco")"
        export S3_SECRET_KEY="$(< "$CREDENTIALS_DIRECTORY/creds_secret_fpco")"
        ${cfg.package}/bin/hackage-mirror-tool \
            --s3-base-url      s3.amazonaws.com \
            --s3-bucket-id     "hackage.fpcomplete.com" \
            --max-connections  10

        echo "NEW BUCKET"

        export S3_ACCESS_KEY="$(< "$CREDENTIALS_DIRECTORY/creds_access_key_r2")"
        export S3_SECRET_KEY="$(< "$CREDENTIALS_DIRECTORY/creds_secret_r2")"
        ${cfg.package}/bin/hackage-mirror-tool \
            --s3-base-url      "$(< "$CREDENTIALS_DIRECTORY/creds_r2_endpoint")" \
            --s3-bucket-id     "hackage-mirror" \
            --max-connections  10
      '';
    };
    systemd.timers.${name} = {
      description = "Fires ${name}.service";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        Unit = "${name}.service";
        OnBootSec = 30;
        # Only fire if the previous run has finished.
        OnUnitInactiveSec = "5 min";
      };
    };
  };
}
