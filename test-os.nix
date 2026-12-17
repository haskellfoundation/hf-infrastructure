{ self, inputs, pkgs }:

pkgs.testers.nixosTest {
  name = "stackage-test";
  nodes.machine = { ... }: {
    virtualisation.emptyDiskImages = [ 512 ];
    boot.supportedFilesystems = [ "zfs" ];
    networking.hostId = "deadbeef";
    imports = [
      inputs.sops-nix.nixosModules.sops
      self.nixosModules.system-common
      self.nixosModules.monitoring-prometheus
      # Exercises the Nix code without paying for Grafana's slow DB migration.
      ({ lib, ... }: { services.grafana.enable = lib.mkForce false; })
      self.nixosModules.zettarepl-target
      self.nixosModules.stackage-curator
      self.nixosModules.hackage-metadata-refresh
      self.nixosModules.hackage-mirror
      self.nixosModules.stackage-server
      self.nixosModules.casa-server
      self.nixosModules.service-watchdog
      self.nixosModules.ghc-perf-import
      self.nixosModules.get-haskellstack-org
      { sops.defaultSopsFile = ./test-sops-file.json;
        sops.age.keyFile = "/etc/test-age-key";
        environment.etc."test-age-key".source = ./test-age-key.txt;
        hardware.systemMemory = 4 * 1024 * 1024 * 1024; # 4 GB

        services.zettarepl-target = {
          enable = true;
          datasets = [ "testpool/data" ];
        };

        services.casa = {
          enable = true;
          tls.enable = true;
          package = pkgs.writeShellScriptBin "casa-server" "exit 0";
          curatorPackage = pkgs.writeShellScriptBin "casa-curator" "exit 0";
        };

        services.hackage-mirror = {
          enable = true;
          package = pkgs.writeShellScriptBin "hackage-mirror-tool" "exit 0";
        };

        services.hackage-metadata-refresh = {
          enable = true;
          package = pkgs.writeShellScriptBin "all-cabal-tool" "exit 0";
        };

        services.service-watchdog = {
          stackage-server = {
            port = 3000;
            endpoint = "/lts";
            timeout = 1;
          };
        };

        services.stackage-server = {
          enable = true;
          tls.enable = true;
          package =
            let
              stubServer = pkgs.writeScriptBin "stackage-server" ''
                #!${pkgs.python3}/bin/python3
                from http.server import HTTPServer, BaseHTTPRequestHandler
                class H(BaseHTTPRequestHandler):
                    def do_GET(self):
                        self.send_response(200)
                        self.end_headers()
                        self.wfile.write(b"OK")
                HTTPServer(("", 3000), H).serve_forever()
              '';
            in pkgs.runCommand "stackage-server-dummy" {} ''
              mkdir -p $out/bin $out/run
              ln -s ${stubServer}/bin/stackage-server $out/bin/stackage-server
              echo '#!/bin/sh' > $out/bin/stackage-server-cron && chmod +x $out/bin/stackage-server-cron
              touch $out/run/config
            '';
        };
        services.get-haskellstack-org = {
          enable = true;
          # Plain HTTP, so Caddy doesn't try ACME from the sandbox.
          virtualHost = "http://get.haskellstack.test";
          package = pkgs.writeShellScriptBin "get-haskellstack-org" ''
            exec ${pkgs.python3}/bin/python3 -m http.server --bind 127.0.0.1 "$PORT"
          '';
        };

        services.ghc-perf-import = {
          enable = true;
          gitlab-bot-package = pkgs.writeShellScriptBin "gitlab-perf-import-service" "exit 0";
          ghc-note-perf-import-package = pkgs.symlinkJoin {
            name="ghc-perf-import";
            paths=[(pkgs.writeShellScriptBin "perf-import-notes" "exit 0")
                   (pkgs.writeShellScriptBin "perf-import-git" "exit 0")];
          };
          git-package =  (pkgs.writeShellScriptBin "git" "mkdir -p ghc;exit 0");
          dbSchema = builtins.toFile "import.sql" ''
          CREATE TABLE test ( id serial PRIMARY KEY);
          '';
          gitlab-token-path = "/dev/null";
        };
      }
    ];
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    # Verify zettarepl user exists with SSH key
    machine.succeed("id zettarepl")
    machine.succeed("grep -q 'ssh-ed25519' /etc/ssh/authorized_keys.d/zettarepl")

    # Create a ZFS pool and dataset, then re-run the activation script
    machine.succeed("zpool create testpool /dev/vdb")
    machine.succeed("zfs create testpool/data")
    machine.succeed("/run/current-system/activate")
    machine.succeed("zfs allow testpool/data | grep -q zettarepl")

    # Verify casa service unit is created and enabled
    machine.succeed("systemctl cat casa")
    machine.succeed("systemctl is-enabled casa")

    # Check key configuration properties
    machine.succeed("systemctl show casa --property=User | grep -q casa")
    machine.succeed("systemctl show casa --property=Environment | grep -q PORT=3001")
    machine.succeed("systemctl show casa --property=Environment | grep -q AUTHORIZED_PORT=3002")
    machine.succeed("systemctl show casa --property=Environment | grep -q DBCONN=postgresql")
    machine.succeed("systemctl show casa --property=After | grep -q postgresql")

    # Verify casa-update service
    machine.succeed("systemctl cat casa-update")
    machine.succeed("systemctl is-enabled casa-update")
    machine.succeed("systemctl show casa-update --property=User | grep -q casa-update")

    # Verify hackage-metadata-refresh service
    machine.succeed("systemctl cat hackage-metadata-refresh")
    machine.succeed("systemctl is-enabled hackage-metadata-refresh")
    machine.succeed("systemctl show hackage-metadata-refresh --property=User | grep -q hackage-metadata-refresh")

    # Verify stackage-server service
    machine.succeed("systemctl cat stackage-server")
    machine.succeed("systemctl is-enabled stackage-server")
    machine.succeed("systemctl show stackage-server --property=User | grep -q stackage-server")

    # Verify stackage-update service and timer
    machine.succeed("systemctl cat stackage-update")

    # Verify health check timers
    machine.succeed("systemctl cat stackage-server-healthcheck.timer")
    machine.succeed("systemctl cat restarter@.service")

    # Verify caddy proxies requests to the stackage-server backend
    machine.wait_for_unit("caddy")
    try:
        machine.wait_for_unit("stackage-server")
    except Exception:
        print(machine.execute("systemctl status stackage-server")[1])
        print(machine.execute("journalctl -u stackage-server --no-pager")[1])
        raise
    machine.wait_for_open_port(3000)
    machine.wait_for_open_port(443)

    # Verify HTTPS with certificate verification
    machine.succeed(
        "curl --resolve www.stackage.org:443:127.0.0.1"
        " --cacert ${./test-ca-cert.pem}"
        " -f https://www.stackage.org/"
    )

    # Verify Prometheus and node_exporter services are configured
    machine.succeed("systemctl cat prometheus")
    machine.succeed("systemctl cat prometheus-node-exporter")
    machine.succeed("systemctl cat zfs-dataset-metrics.timer")

    # Caddy counts the request above under its site
    machine.succeed(
        "curl -sf http://localhost:2019/metrics"
        " | grep 'caddy_http_response_size_bytes_count{.*host=\"www.stackage.org\"' > /dev/null"
    )

    # Verify watchdog health check passes when service is up
    machine.succeed("systemctl start stackage-server-healthcheck")

    # Verify watchdog restarts a stopped service
    machine.succeed("systemctl stop stackage-server")
    machine.fail("curl --silent --max-time 1 http://localhost:3000/lts")
    # Trigger the health check — it should fail and fire restarter@stackage-server
    machine.fail("systemctl start stackage-server-healthcheck")
    machine.wait_for_unit("stackage-server")
    machine.wait_for_open_port(3000)
    machine.succeed("curl --silent --max-time 5 http://localhost:3000/lts")
    # get-haskellstack-org answers behind Caddy
    machine.wait_for_unit("get-haskellstack-org")
    machine.wait_for_open_port(3003)
    machine.succeed("curl -f -H 'Host: get.haskellstack.test' http://127.0.0.1/")

    # ghc-note-perf-import
    machine.succeed("systemctl cat ghc-note-perf-import.timer")
    machine.succeed("systemctl is-enabled ghc-note-perf-import.timer")
    machine.succeed("systemctl cat ghc-note-perf-import.service")
    machine.succeed("systemctl start ghc-note-perf-import.service --wait")
    machine.succeed("stat /var/cache/ghc-perf/ghc")
    # ghc-perf-import gitlab bot
    machine.succeed("systemctl cat ghc-perf-import-gitlab-bot.service")
    machine.succeed("systemctl is-enabled ghc-perf-import-gitlab-bot.service")
  '';
}
