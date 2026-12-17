{
  nixConfig.substituters = [
    "https://cache.nixos.org"
    "https://stackage-infrastructure.cachix.org"
  ];
  nixConfig.trusted-public-keys = [
    "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
    "stackage-infrastructure.cachix.org-1:R3E1FYE8IKCNbUWCvVhsnlLJ4FC6onEQLhQX2kY0ufQ="
  ];

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixos-26.11/nixexprs.tar.zst";

    # LTS 15.6 (GHC 8.8.3)
    nixpkgs-2009.url = "github:nixos/nixpkgs/nixos-20.09";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = inputs@{ self, ... }: {
    nixosModules.system-common = ./modules/system-common.nix;
    nixosModules.zettarepl-target = ./modules/zettarepl-target.nix;
    nixosModules.stackage-curator = ./stackage-builder/nixos-modules/stackage-curator.nix;
    nixosModules.hackage-metadata-refresh = ./stackage-builder/nixos-modules/hackage-metadata-refresh.nix;
    nixosModules.stackage-server = ./stackage-builder/nixos-modules/stackage-server.nix;
    nixosModules.casa-server = ./stackage-builder/nixos-modules/casa-server.nix;
    nixosModules.zfs-dataset-metrics = ./modules/zfs-dataset-metrics.nix;
    nixosModules.monitoring-prometheus = ./modules/monitoring-prometheus.nix;
    nixosModules.service-watchdog = ./modules/service-watchdog.nix;
    nixosModules.ghc-perf-import = ./modules/ghc-perf-import.nix;
    nixosModules.get-haskellstack-org = ./stackage-builder/nixos-modules/get-haskellstack-org.nix;
    nixosModules.hackage-mirror = ./stackage-builder/nixos-modules/hackage-mirror.nix;


    nixosModules.hf-cert-1 = {
      imports = [
        ./hf-cert-1
        self.nixosModules.system-common
        inputs.disko.nixosModules.disko
        inputs.sops-nix.nixosModules.sops
        # haskell-certification module imported by deployment repo
      ];
    };

    ##
    ## CASA SERVER
    ##

    # FIXME extract from flake.nix, as above

    # Just used to define the casa package.
    overlays.casa =
      let
        myPackage = "casa";
        hsOverlay = pkgs: self: super: {
          ${myPackage} = pkgs.haskell.lib.buildStackProject {
            name = myPackage;
            src = builtins.fetchGit {
              url = "https://github.com/commercialhaskell/${myPackage}.git";
              rev = "9ce3ae6653120ca00b898c193ee5c9955b697d34";
            };
            ghc = pkgs.haskell.compiler.ghc8107;
            buildInputs = [ pkgs.zlib pkgs.git pkgs.postgresql ];
            # FIXME: Shifting the tests to lts-15.6 proved too much work, so
            # I've disabled them.
            checkPhase = "";
          };
        };
      in final: prev: {
        myHaskellPackages = prev.haskellPackages.override {
          overrides = hsOverlay final;
        };
      };
    packages.x86_64-linux.casa =
      let
        myPkgs = import inputs.nixpkgs-2009 {
          system = "x86_64-linux"; overlays = [ self.overlays.casa ];
        };
      in myPkgs.myHaskellPackages.casa;

    devShells.x86_64-linux.default = inputs.nixpkgs.legacyPackages.x86_64-linux.mkShell {
      buildInputs = [ inputs.sops-nix.packages.x86_64-linux.default ];
    };

    checks."x86_64-linux".test-vm = inputs.nixpkgs.legacyPackages."x86_64-linux".callPackage ./test-os.nix { inherit self inputs; };
  };
}
