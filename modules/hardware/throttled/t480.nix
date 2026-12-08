{ ... }:
{
  # throttled is enabled by nixos-hardware's lenovo-thinkpad-t480 profile.
  # throttled >= 0.13 introspects org.freedesktop.UPower at startup and exits
  # if it is not on the system bus. The nixpkgs module does not declare this.
  services.upower.enable = true;
}
