{ ... }:
let
  wolfSlot0 = {
    tcp = { https = 47984; http = 47989; rtsp = 48010; };
    udp = { control = 47999; video = 48100; audio = 48200; };
  };
  # Browser play: the service relays to the gate; browsers send WebRTC to the range.
  bridgeSlot0 = {
    gate = 48289;
    webrtc = { from = 48299; to = 48308; };
  };
in
{
  networking.firewall = {
    allowedTCPPorts = builtins.attrValues wolfSlot0.tcp ++ [ bridgeSlot0.gate ];
    allowedUDPPorts = builtins.attrValues wolfSlot0.udp;
    allowedUDPPortRanges = [ bridgeSlot0.webrtc ];
  };
}
