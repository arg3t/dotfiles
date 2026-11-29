{ ... }:

{
  virtualisation.docker = {
    enable = true;
    # Docker otherwise sets the FORWARD policy to DROP, which cuts off Incus
    # and libvirt guests: https://linuxcontainers.org/incus/docs/main/howto/network_bridge_firewalld/#prevent-connectivity-issues-with-incus-and-docker
    daemon.settings.ip-forward-no-drop = true;
  };

  # Incus manages LXC system containers and QEMU VMs; it requires nftables.
  virtualisation.incus.enable = true;
  networking.nftables.enable = true;

  virtualisation.libvirtd.enable = true;

  # The NixOS firewall blocks DHCP and DNS from guests on these bridges:
  # https://wiki.nixos.org/wiki/Incus#Networking/Firewall
  networking.firewall.trustedInterfaces = [
    "incusbr0"
    "virbr0"
  ];

  # Each of these groups gives root-equivalent access.
  users.users.yeet.extraGroups = [
    "docker"
    "incus-admin"
    "libvirtd"
  ];
}
