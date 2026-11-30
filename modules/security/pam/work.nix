{ ... }:
{
  # Secret Service provider for Electron safeStorage / libsecret clients (T3
  # Code desktop, Element, Signal, Brave's cookie key). Nothing provided
  # org.freedesktop.secrets before, so these apps fell back to plain text or
  # reported secure storage as unavailable.
  services.gnome.gnome-keyring.enable = true;

  # GUI to inspect, unlock or reset the keyring if it gets stuck.
  programs.seahorse.enable = true;

  security.pam.services = {
    # greetd autologin has no password, so the keyring starts locked here and
    # the first client that needs it shows the unlock dialog. The session hook
    # still starts the daemon in the login session.
    greetd.enableGnomeKeyring = true;

    # hyprlock authenticates against a PAM service of its own name and falls
    # back to "su" when it is missing. Defining it lets the password typed at
    # the lock screen also unlock the keyring, provided the keyring password
    # matches the login password.
    hyprlock.enableGnomeKeyring = true;
  };
}
