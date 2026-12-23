# pi-bg-bash Pi extension (https://github.com/gvanderclay/pi-bg-bash).
#
# Replaces Pi's bash tool with the same tool plus a `background` flag and wakes
# the agent when the job exits. Pi loads the TypeScript entry itself and supplies
# the peer packages; there are no other dependencies, so the published npm
# tarball is used unmodified. Review the source before changing the version.
{ fetchzip }:
fetchzip {
  name = "pi-bg-bash-0.8.0";
  url = "https://registry.npmjs.org/pi-bg-bash/-/pi-bg-bash-0.8.0.tgz";
  hash = "sha256-wK2gXVol8VKrRk6Aw3cTLlm9uwEBALdKJ7D0m8NedrU=";
}
