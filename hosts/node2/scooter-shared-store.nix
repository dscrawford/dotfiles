# Trial of Scooter's shared sandbox store: a TRUSTED nix daemon socket for sandbox pods.
# SECURITY: any pod mounting /run/scooter-nix-daemon is effectively root on node2.
{ scooter-shared-store }:
{
  imports = [ "${scooter-shared-store}/modules/node/shared-nix-store.nix" ];
  services.scooterSharedStore = {
    enable = true;
    # Builds run here, outside pod limits: yield CPU to pods and cap memory at half the node.
    sliceConfig = { CPUWeight = "50"; MemoryMax = "50%"; };
  };
}
