# Quantierra ad hoc lanes on hal9000: factory-worker-setup's NixOS module (services.qre-adhoc), like any ad hoc host,
# configured with NO lane. hal9000 is James's desktop and runs no Quantierra factory worker or CI runner (James
# 2026-12-10): the hand-wired units (factory-runner-hal9000-{1,2}, github-runner-{qre-rust,ci-light,factory-ci}-{1,2})
# and desk mode are gone. To run lanes here again, raise the counts below (or drop the override to use
# hosts/hal9000.json in factory-worker-setup) and follow its README "NixOS hosts".
{ inputs, lib, ... }:
{
  services.qre-adhoc = {
    enable = true;
    backend = "system";
    name = "hal9000";
    host = lib.recursiveUpdate (lib.importJSON "${inputs.factory-worker-setup}/hosts/hal9000.json") {
      workers.lanes = 0;
      ci.factory.lanes = 0;
      ci.light.lanes = 0;
      ci.rust.lanes = 0;
    };
  };
}
