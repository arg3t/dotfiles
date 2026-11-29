{ pkgs, ... }:

# Headless server on the former crux desktop hardware. Reach it over SSH; after
# a reboot, unlock the LUKS disks over SSH on port 2222 (initrd) first.
let
  sshKeys = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQDMRnuUh3E9B+2KjRRGCP1Lauh7CBfhXeiyNg0ulSMH40IDwOAeB35+HkLtrEn0F6kRKV5ptl/L5RNU9oUGACxBTXX3VJxzceHs5oEE4Atx0y4bh+0LJ+nQ6hLkBnMqaFRwTX+yxEwlH+jYXztgutkLjQdMhvnXEyv8tdql1mv+Ux8fGuZkX6tlLeQsEYzrWugbT6OHuu1OfgQsQBqjWGGBoIxDBQTZ3GtoyHR2VbPMRhHd/iqwsppeoQ962H5aAg0f+DBtyFwGo7fHc7J0ezM+O/keWfhQ5UA3DlFI3zzcltKFNn/rDp+KjccGjbeHDSO7SblR1mCc98bliw5bWtfXiqjLgrMZs2VlLUZ+bWMpP11cl2dKYniwJ7QE+ZdA+pKPKSv85iNPoUNu7V447pkt0fq//YGFOccVm4wzI5rM169VVFSyroV/1BfAN75ZsQQMF9IefaUrmEx7hnu3nXBecKjpYtX3LhPpKsDsjLTjap7GIseWJmg93xF3GrMLs7k= yigit@tatooine"
  ];
  lanInterface = "enp4s0";
  address = "192.168.1.10";
  gateway = "192.168.1.1";

  # Container and VM state lives on the /nix disk (kryptnix), outside the root
  # subvolume that impermanence wipes on every boot. Create each subvolume once.
  stateVolume = subvol: {
    device = "/dev/mapper/kryptnix";
    fsType = "btrfs";
    options = [
      "subvol=${subvol}"
      "noatime"
    ];
  };
in
{
  imports = [
    ../hardware/fornax.nix

    ../modules/nix.nix
    ../modules/base.nix
    ../modules/users.nix
    ../modules/impermanence.nix

    ../modules/nvidia.nix
    ../modules/virtualisation.nix

    ../home/base.nix
    ../home/env.nix
    ../home/scripts.nix
    ../home/shell.nix
    ../home/terminal.nix
    ../home/git.nix
    ../home/packages-cli.nix
    ../home/packages-dev.nix
    ../home/packages-nix.nix
    ../home/packages-editor.nix
  ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  boot.kernelPackages = pkgs.linuxPackages_latest;

  networking.hostName = "fornax";

  users.users.yeet.openssh.authorizedKeys.keys = sshKeys;

  # Remote LUKS unlock: https://wiki.nixos.org/wiki/Remote_disk_unlocking
  # `ssh -p 2222 root@192.168.1.10` runs `systemctl default`, which asks for the
  # passphrase of each LUKS device and then continues the boot.
  boot.initrd.availableKernelModules = [ "igb" ];
  boot.initrd.network.ssh = {
    enable = true;
    port = 2222;
    # Copied into the initrd on /boot, which is not encrypted.
    hostKeys = [ "/persist/secrets/initrd/ssh_host_ed25519_key" ];
    authorizedKeys = map (key: ''command="systemctl default" ${key}'') sshKeys;
  };
  boot.initrd.systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = lanInterface;
      address = [ "${address}/24" ];
      routes = [ { Gateway = gateway; } ];
    };
  };

  # Same static address after boot, so unlock (2222) and SSH (22) share one IP.
  networking.networkmanager.ensureProfiles.profiles.lan = {
    connection = {
      id = "lan";
      type = "ethernet";
      interface-name = lanInterface;
    };
    ipv4 = {
      method = "manual";
      address1 = "${address}/24,${gateway}";
      dns = "${gateway};";
    };
    ipv6.method = "auto";
  };

  fileSystems."/var/lib/docker" = stateVolume "docker";
  fileSystems."/var/lib/incus" = stateVolume "incus";
  fileSystems."/var/lib/libvirt" = stateVolume "libvirt";

  fileSystems."/swap" = {
    device = "/dev/mapper/krypt";
    fsType = "btrfs";
    options = [
      "subvol=swap"
      "noatime"
    ];
  };
  swapDevices = [
    {
      device = "/swap/swapfile";
      size = 16 * 1024;
    }
  ];

  # Nothing can wake a headless box from suspend remotely.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  system.stateVersion = "26.05";
}
