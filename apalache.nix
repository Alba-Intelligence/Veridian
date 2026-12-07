{
  lib,
  stdenv,
  fetchzip,
  makeWrapper,
  jdk,
}:
stdenv.mkDerivation {
  pname = "apalache";
  version = "0.63.0";

  src = fetchzip {
    url = "https://github.com/apalache-mc/apalache/releases/download/v0.63.0/apalache-0.63.0.zip";
    hash = "sha256-7Z9/wXXjG5BwFGWhYuNX+mbFe3Ijrd1FVkA6QjvuZMQ=";
  };

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/apalache $out/bin
    cp -r . $out/share/apalache/

    exe="$(
      find "$out/share/apalache" -type f \( \
        -name apalache -o \
        -name apalache-mc \
      \) -perm -u+x | head -n 1
    )"

    if [ -z "$exe" ]; then
      echo "Could not find an Apalache executable in the release archive"
      find "$out/share/apalache" -maxdepth 3 -type f | sort
      exit 1
    fi

    makeWrapper "$exe" "$out/bin/apalache" \
      --prefix PATH : ${lib.makeBinPath [ jdk ]}

    runHook postInstall
  '';

  meta = {
    description = "Symbolic model checker for TLA+ and Quint";
    homepage = "https://github.com/apalache-mc/apalache";
    license = lib.licenses.asl20;
    mainProgram = "apalache";
  };
}
