{ ... }:
let
  wolfSlot0 = {
    tcp = { https = 47984; http = 47989; rtsp = 48010; };
    udp = { control = 47999; video = 48100; audio = 48200; };
  };
in
{
  networking.firewall = {
    allowedTCPPorts = builtins.attrValues wolfSlot0.tcp;
    allowedUDPPorts = builtins.attrValues wolfSlot0.udp;
  };
}
