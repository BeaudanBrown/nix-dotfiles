# pi-web-access Pi extension (https://github.com/nicobailon/pi-web-access).
#
# Pi loads the TypeScript entry with jiti, so nothing is compiled: this only
# vendors the runtime npm dependencies next to the sources. Pi supplies the
# host packages (@earendil-works/*, typebox) itself; they are dev/peer-only in
# the lockfile and are omitted so a physical copy cannot shadow Pi's mapping.
{
  buildNpmPackage,
  fetchFromGitHub,
}:
buildNpmPackage (finalAttrs: {
  pname = "pi-web-access";
  version = "0.48.0";

  src = fetchFromGitHub {
    owner = "nicobailon";
    repo = "pi-web-access";
    tag = "v${finalAttrs.version}";
    hash = "sha256-kvxwqQzvUEvBU8URxTCe4hGbWiUa41TbsdtdiM6+GqE=";
  };

  npmDepsHash = "sha256-kmyoh7lvHssAhSBU2qKqk9ElGgm6Z5BZUtBjy1+hri4=";

  # Runtime dependencies only; no build step (Pi transpiles index.ts itself).
  npmInstallFlags = [
    "--omit=dev"
    "--omit=peer"
  ];
  npmPruneFlags = [
    "--omit=dev"
    "--omit=peer"
  ];
  dontNpmBuild = true;

  # Keep the source tree (index.ts and siblings) plus node_modules as-is.
  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r . $out/
    rm -rf $out/test $out/eval $out/evidence $out/.github
    runHook postInstall
  '';

  meta = {
    description = "Web search, page fetching and GitHub cloning for the Pi coding agent";
    homepage = "https://github.com/nicobailon/pi-web-access";
  };
})
