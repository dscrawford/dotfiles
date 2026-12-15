# hosts/node3/storage.nix
# mdadm RAID6 array backing Longhorn disk "data". Creation and growth:
# docs/node3-storage.md. xfs because ext4's 16 TiB file limit caps a Longhorn
# replica, hence a volume.
#
# The SAS drives enumerate ~8s after local-fs.target, udev's incremental
# assembly does not pick them up, and with `nofail` the node used to boot
# without the array while Longhorn quietly adopted the empty mountpoint on the
# root fs as the disk (docs/reboot-resilience-research.md, 2026-09-02). Hence:
# an explicit ARRAY line, the personalities loaded up front, a retrying
# assemble unit the mount depends on, kubelet/containerd refusing to start
# without the mounts, and immutable mountpoints so Longhorn cannot write a
# disk config onto the root fs.
{ pkgs, lib, ... }:

let
  arrays = {
    data = {
      device = "/dev/md1";
      arrayUUID = "5867dae4:814c13ca:74515fd7:5cf25f31";
      mountPoint = "/mnt/data";
      fsUUID = "6a2d6a11-9f14-4161-846c-ea2c7691c9cc";
      fsType = "xfs";
    };
  };
  mountPoints = lib.mapAttrsToList (_: a: a.mountPoint) arrays;
  mountUnit = mountPoint: "${lib.removePrefix "-" (builtins.replaceStrings [ "/" ] [ "-" ] mountPoint)}.mount";
in
{
  boot = {
    swraid = {
      enable = true;
      mdadmConf = ''
        MAILADDR root
        DEVICE partitions
      '' + lib.concatStrings (lib.mapAttrsToList (_: a: ''
        ARRAY ${a.device} metadata=1.2 UUID=${a.arrayUUID}
      '') arrays);
    };
    initrd.availableKernelModules = [ "mpt3sas" ];
    kernelModules = [ "md_mod" "raid456" ];
  };

  services.udev.extraRules = ''
    SUBSYSTEM=="block", KERNEL=="md*", ACTION=="add|change", TEST=="md/stripe_cache_size", ATTR{md/stripe_cache_size}="16384"
  '';

  systemd.services = lib.mapAttrs' (name: a: lib.nameValuePair "mdadm-assemble-${name}" {
    description = "Assemble ${a.device} for ${a.mountPoint}";
    wantedBy = [ "multi-user.target" ];
    before = [ (mountUnit a.mountPoint) ];
    after = [ "systemd-udev-settle.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.mdadm pkgs.coreutils pkgs.gnugrep ];
    script = let state = "/sys/block/${baseNameOf a.device}/md/array_state"; in ''
      running() {
        [ -r ${state} ] || return 1
        case "$(cat ${state})" in clear|inactive) return 1 ;; esac
      }
      stop_if_inactive() {
        if [ -e ${a.device} ] && ! running; then mdadm --stop ${a.device} >/dev/null 2>&1 || true; fi
      }
      for i in $(seq 1 90); do
        if running; then
          mdadm --detail ${a.device} | grep -E 'State :|Active Devices|Failed Devices' || true
          exit 0
        fi
        stop_if_inactive
        if [ "$i" -le 45 ]; then
          mdadm --assemble --scan --uuid=${a.arrayUUID} --no-degraded >/dev/null 2>&1 || true
        else
          [ "$i" -eq 46 ] && echo "mdadm-assemble-${name}: members still missing after 90s; starting degraded" >&2
          mdadm --assemble --scan --uuid=${a.arrayUUID} --run >/dev/null 2>&1 || true
        fi
        sleep 2
      done
      stop_if_inactive
      echo "mdadm-assemble-${name}: array ${a.arrayUUID} did not start" >&2
      exit 1
    '';
  }) arrays // {
    containerd.unitConfig.RequiresMountsFor = mountPoints;
    kubelet.unitConfig = {
      RequiresMountsFor = mountPoints;
      # Assert, not Condition: a failed Condition is skipped silently and never
      # retried, which would leave the node quietly out of the cluster.
      AssertPathIsMountPoint = mountPoints;
    };
  };

  fileSystems = lib.mapAttrs' (name: a: lib.nameValuePair a.mountPoint {
    device = "/dev/disk/by-uuid/${a.fsUUID}";
    inherit (a) fsType;
    # nofail keeps the node bootable and reachable without the array; the
    # hard requirement lives on kubelet/containerd above instead.
    options = [
      "defaults"
      "noatime"
      "nofail"
      "x-systemd.requires=mdadm-assemble-${name}.service"
      "x-systemd.device-timeout=120s"
    ];
  }) arrays;

  # Longhorn regenerates longhorn-disk.cfg on an empty directory that matches
  # its recorded disk UUID, so deleting the stray cfg is not a safeguard;
  # making the directory immutable makes that generation fail and the disk
  # NotReady instead.
  system.activationScripts.storageMountpointImmutable = lib.stringAfter [ "specialfs" ] (
    lib.concatMapStrings (mountPoint: ''
      mkdir -p ${mountPoint}
      if ! ${pkgs.util-linux}/bin/mountpoint -q ${mountPoint}; then
        ${pkgs.e2fsprogs}/bin/chattr +i ${mountPoint} || true
      fi
    '') mountPoints
  );
}
