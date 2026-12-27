# Stops, then kills, allowlisted jobs before macOS runs out of memory.
{ lib, stdenv }:
stdenv.mkDerivation {
  pname = "memory-guard";
  version = "1.0.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./memory-guard.c
      ./policy-test.c
    ];
  };
  buildPhase = ''
    runHook preBuild
    $CC -std=gnu17 -O2 -Wall -Wextra -Werror -o memory-guard memory-guard.c -lbsm
    runHook postBuild
  '';
  doCheck = true;
  checkPhase = ''
    runHook preCheck
    $CC -std=gnu17 -Wall -Wextra -Wno-unused-function -o policy-test policy-test.c -lbsm
    ./policy-test
    runHook postCheck
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 memory-guard "$out/bin/memory-guard"
    runHook postInstall
  '';
  meta = {
    description = "Stops, then kills, allowlisted jobs before macOS runs out of memory";
    license = lib.licenses.mit;
    mainProgram = "memory-guard";
    platforms = lib.platforms.darwin;
  };
}
