{ config, lib, pkgs, ... }:
let
  nodeExporterPort = 9100;
  zfsExporterPort = 9134;
  prometheusPort = 9090;
in
{
  imports = [ ./zfs-dataset-metrics.nix ];

  services.prometheus = {
    enable = true;
    port = prometheusPort;
    retentionTime = "90d";
    scrapeConfigs = [
      {
        job_name = "node";
        scrape_interval = "15s";
        static_configs = [
          { targets = [
            "localhost:${toString nodeExporterPort}"
            "localhost:${toString zfsExporterPort}"
          ]; }
        ];
      }
    ] ++ lib.optional config.services.caddy.enable {
      job_name = "caddy";
      scrape_interval = "15s";
      static_configs = [ { targets = [ "localhost:2019" ]; } ];
    };
  };

  # Request and byte counts per site, served on Caddy's admin endpoint.
  services.caddy.globalConfig = lib.mkIf config.services.caddy.enable ''
    metrics {
      per_host
    }
  '';

  services.prometheus.exporters.node = {
    port = nodeExporterPort;
  };

  services.prometheus.exporters.zfs = {
    enable = true;
    port = zfsExporterPort;
  };

  sops.secrets."grafana/secret_key" = lib.mkIf config.services.grafana.enable {
    owner = "grafana";
  };

  services.grafana = {
    enable = true;
    settings.server.http_port = 8600;
    settings."auth.anonymous".enabled = true;
    settings.security.secret_key =
      "$__file{${config.sops.secrets."grafana/secret_key".path}}";

    provision = {
      enable = true;
      datasources = {
        settings = {
          datasources = [
            {
              name = "Prometheus";
              type = "prometheus";
              url = "http://localhost:${toString prometheusPort}";
              isDefault = true;
            }
          ];
        };
      };
    };
  };
}
