{
  stdenv,
  swift
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "npmpd";
  version = "2.12.3";

  src = ./src;

  buildInputs = [
    swift
  ];

  buildPhase = ''
  runHook preBuild
 
  swiftc \
    -O \
    -parse-as-library \
    -target arm64-macos13.0 \
    MPDConnection.swift \
    NowPlayingBridge.swift \
    NowPlayingMPDApp.swift \
    MPDSettings.swift \
    -framework AppKit \
    -framework ImageIO \
    -framework MediaPlayer \
    -framework Network \
    -o npmpd
  
  runHook preBuild
  '';

 installPhase = ''
  runHook preInstall

  mkdir -p $out/bin
  cp npmpd $out/bin

  runHook postInstall
  '';

  meta = {
    mainProgram = "npmpd";
  };
})
