#!/usr/bin/env bash
# 08 REMOTE — compilação local no macOS ARM64 (MacBook M1/M2/M3), espelhando o job
# build-for-macOS do workflow build-08remote.yml (fork eogui08/08-remote, branch 08remote).
#
# Uso:
#   bash mac-build.sh            # diagnóstico (padrão): só lê, não instala nem altera nada
#   bash mac-build.sh install    # instala o que falta, perguntando antes de cada item
#   bash mac-build.sh build      # compila e gera 08-REMOTE-macOS-ARM64.dmg + .sha256
#   bash mac-build.sh package    # só empacota um app já compilado (sem recompilar)
#   bash mac-build.sh ci         # nuvem (Codemagic): sem perguntas; 1ª execução só prepara o cache do vcpkg
#   Variáveis: MB_YES=1 (responde sim), MB_SRC=<clone já existente, não é resetado>, MB_OUT=<pasta de saída>
#
# Tudo fica em ~/08remote-build (código, Flutter, vcpkg, caches). Nada usa sudo, nada mexe no
# Gatekeeper/SIP, nada é enviado para fora. O DMG sai SEM assinatura Apple (ver instruções).
set -uo pipefail

# --- versões fixadas pelo workflow oficial (não alterar sem regenerar o CI) ---
REPO="https://github.com/eogui08/08-remote.git"; BRANCH="08remote"
VERSION="1.5.5"
FLUTTER_VER="3.44.9"          # FLUTTER_MACOS_ARM_VERSION
RUST_BUILD="1.81"             # MAC_RUST_VERSION
RUST_BRIDGE="1.75"            # bridge.yml RUST_VERSION
FRB_VER="1.80.1"              # FLUTTER_RUST_BRIDGE_VERSION
EXPAND_VER="1.0.95"           # CARGO_EXPAND_VERSION
VCPKG_COMMIT="9e593bb18ea69cc5095e012465dcd675a822ed0d"
MIN_MACOS="12.3"
NEED_GB=35

W="$HOME/08remote-build"; SRC="${MB_SRC:-$W/src}"; FLUTTER_DIR="$W/flutter"; VCPKG_DIR="$W/vcpkg"
OUT="${MB_OUT:-$W/out}"; LOG="$W/build.log"; ARCHIVES="$HOME/.cache/vcpkg/archives"
BREW_PKGS=(llvm create-dmg pkg-config nasm gnu-sed cocoapods)

ok(){ printf '  \033[32m[ok]\033[0m %s\n' "$*"; }
no(){ printf '  \033[31m[falta]\033[0m %s\n' "$*"; MISSING=$((MISSING+1)); }
wa(){ printf '  \033[33m[aviso]\033[0m %s\n' "$*"; }
ask(){ [ "${MB_YES:-}" = 1 ] && { echo "  → $1 sim (MB_YES)"; return 0; }; read -r -p "  → $1 [s/N] " r </dev/tty; [[ "$r" =~ ^[sSyY]$ ]]; }
brew_env(){ [ -x /opt/homebrew/bin/brew ] && eval "$(/opt/homebrew/bin/brew shellenv)"; }
paths(){ brew_env; export PATH="$FLUTTER_DIR/bin:$HOME/.cargo/bin:$PATH"
  command -v brew >/dev/null && export PATH="$(brew --prefix gnu-sed 2>/dev/null)/libexec/gnubin:$PATH"; }

diagnose(){
  MISSING=0; paths
  echo "== 08 REMOTE — diagnóstico do Mac (nada será alterado) =="
  [ "$(uname -m)" = arm64 ] && ok "CPU Apple Silicon (arm64)" || no "CPU não é arm64 ($(uname -m))"
  v=$(sw_vers -productVersion); [ "$(printf '%s\n' "$MIN_MACOS" "$v" | sort -V | head -1)" = "$MIN_MACOS" ] \
    && ok "macOS $v (mínimo $MIN_MACOS)" || no "macOS $v < $MIN_MACOS"
  free=$(df -g "$HOME" | awk 'NR==2{print $4}')
  [ "${free:-0}" -ge $NEED_GB ] && ok "espaço livre ${free} GB (precisa ~${NEED_GB} GB)" || no "espaço livre ${free} GB < ${NEED_GB} GB"
  if xcodebuild -version >/dev/null 2>&1; then ok "$(xcodebuild -version | head -1) (completo)"
  else no "Xcode completo (App Store, grátis). Só Command Line Tools não basta"; fi
  xcode-select -p >/dev/null 2>&1 && ok "xcode-select: $(xcode-select -p)" || no "Command Line Tools"
  command -v brew >/dev/null && ok "Homebrew $(brew --version | head -1 | cut -d' ' -f2)" || no "Homebrew (https://brew.sh)"
  for t in git python3 curl unzip; do command -v $t >/dev/null && ok "$t" || no "$t"; done
  if command -v brew >/dev/null; then for p in "${BREW_PKGS[@]}"; do
    brew list --versions "$p" >/dev/null 2>&1 && ok "brew: $p" || no "brew: $p"; done; fi
  if command -v rustup >/dev/null; then ok "rustup $(rustup -V 2>/dev/null | cut -d' ' -f2)"
    for tc in $RUST_BUILD $RUST_BRIDGE; do rustup toolchain list | grep -q "^$tc" && ok "Rust $tc" || no "Rust $tc"; done
    rustup target list --toolchain $RUST_BUILD --installed 2>/dev/null | grep -q aarch64-apple-darwin && ok "alvo aarch64-apple-darwin" || no "alvo aarch64-apple-darwin"
  else no "rustup (https://rustup.rs)"; fi
  [ -x "$HOME/.cargo/bin/flutter_rust_bridge_codegen" ] && ok "flutter_rust_bridge_codegen (cache)" || wa "flutter_rust_bridge_codegen será compilado no build (cache em ~/.cargo)"
  if [ -x "$FLUTTER_DIR/bin/flutter" ]; then fv=$("$FLUTTER_DIR/bin/flutter" --version 2>/dev/null | head -1)
    [[ "$fv" == *"$FLUTTER_VER"* ]] && ok "$fv (em $FLUTTER_DIR)" || no "Flutter $FLUTTER_VER (achado: $fv)"
  else no "Flutter $FLUTTER_VER (privado em $FLUTTER_DIR, não mexe no seu Flutter)"; fi
  [ -x "$VCPKG_DIR/vcpkg" ] && ok "vcpkg em $VCPKG_DIR" || no "vcpkg @${VCPKG_COMMIT:0:7} (em $VCPKG_DIR)"
  [ -d "$SRC/.git" ] && ok "código 08 REMOTE em $SRC ($(git -C "$SRC" log -1 --format=%h))" || wa "código será clonado de $REPO ($BRANCH)"
  [ -d "$HOME/.cache/vcpkg/archives" ] && ok "cache binário vcpkg existente (reutilizado)"
  echo; if [ $MISSING -eq 0 ]; then echo "PRONTO. Próximo: bash $0 build"
  else echo "$MISSING item(ns) faltando. Próximo: bash $0 install  (pergunta antes de cada um)"; fi
}

install(){
  paths; mkdir -p "$W"
  xcodebuild -version >/dev/null 2>&1 || { echo "Instale o Xcode pela App Store (grátis), abra-o uma vez para aceitar a licença e rode de novo."; exit 1; }
  if ! command -v brew >/dev/null; then
    echo "Homebrew ausente. Instalação oficial (rode você mesmo, ela pede sua senha):"
    echo '  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'; exit 1; fi
  miss=(); for p in "${BREW_PKGS[@]}"; do brew list --versions "$p" >/dev/null 2>&1 || miss+=("$p"); done
  [ ${#miss[@]} -gt 0 ] && ask "brew install ${miss[*]}?" && brew install "${miss[@]}"
  if ! command -v rustup >/dev/null; then
    ask "Instalar rustup (instalador oficial rustup.rs, sem sudo)?" && curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain none --no-modify-path
    export PATH="$HOME/.cargo/bin:$PATH"; fi
  if command -v rustup >/dev/null; then for tc in $RUST_BUILD $RUST_BRIDGE; do
    rustup toolchain list | grep -q "^$tc" || { ask "Instalar Rust $tc (+rustfmt, aarch64-apple-darwin)?" && rustup toolchain install $tc --profile minimal -c rustfmt -t aarch64-apple-darwin; }; done; fi
  if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
    ask "Baixar Flutter $FLUTTER_VER oficial (git, ~2 GB) em $FLUTTER_DIR?" && git clone --depth 1 -b "$FLUTTER_VER" https://github.com/flutter/flutter.git "$FLUTTER_DIR" && "$FLUTTER_DIR/bin/flutter" --version; fi
  if [ ! -x "$VCPKG_DIR/vcpkg" ]; then
    ask "Baixar vcpkg @${VCPKG_COMMIT:0:7} em $VCPKG_DIR?" && { [ -d "$VCPKG_DIR/.git" ] || git clone https://github.com/microsoft/vcpkg.git "$VCPKG_DIR"; } \
      && git -C "$VCPKG_DIR" checkout -q "$VCPKG_COMMIT" && "$VCPKG_DIR/bootstrap-vcpkg.sh" -disableMetrics; fi
  echo; diagnose
}

prepare_src(){
  if [ -n "${MB_SRC:-}" ]; then echo "usando clone existente: $SRC"
  elif [ -d "$SRC/.git" ]; then git -C "$SRC" fetch -q origin "$BRANCH"; git -C "$SRC" reset -q --hard "origin/$BRANCH"; git -C "$SRC" clean -qfdx -e target -e flutter/build -e flutter/.dart_tool
  else git clone -b "$BRANCH" --recurse-submodules "$REPO" "$SRC"; fi
  git -C "$SRC" submodule update --init --recursive -q; cd "$SRC"; echo "commit: $(git log -1 --format='%h %s')"
}
vcpkg_deps(){ export VCPKG_ROOT="$VCPKG_DIR"; "$VCPKG_ROOT/vcpkg" install --x-install-root="$VCPKG_ROOT/installed"; }

build(){
  diagnose | tail -1 | grep -q PRONTO || { diagnose; echo "Resolva os itens acima antes do build."; exit 1; }
  paths; mkdir -p "$OUT" "$W"; exec > >(tee "$LOG") 2>&1; set -e
  echo "== build 08 REMOTE macOS ARM64 — log em $LOG =="
  prepare_src
  # Flutter (cópia privada): mesmos ajustes do CI
  flutter config --no-analytics >/dev/null; flutter config --no-enable-swift-package-manager
  sed -i -e 's/^\(\s*\)_setFramesEnabledState(false);/\1\/\/_setFramesEnabledState(false);/' "$FLUTTER_DIR/packages/flutter/lib/src/scheduler/binding.dart"
  bash .github/patches/apply_flutter_3.44_source_patches.sh
  ( cd flutter && flutter pub get --enforce-lockfile )
  # bridge (job generate-bridge, variante Flutter 3.44)
  cargo +$RUST_BRIDGE install cargo-expand --version $EXPAND_VER --locked
  cargo +$RUST_BRIDGE install flutter_rust_bridge_codegen --version $FRB_VER --features uuid --locked
  RUSTUP_TOOLCHAIN=$RUST_BRIDGE flutter_rust_bridge_codegen --rust-input ./src/flutter_ffi.rs --dart-output ./flutter/lib/generated_bridge.dart --c-output ./flutter/macos/Runner/bridge_generated.h
  cp ./flutter/macos/Runner/bridge_generated.h ./flutter/ios/Runner/bridge_generated.h
  # dependências nativas (cache binário padrão em ~/.cache/vcpkg é reutilizado)
  vcpkg_deps
  # alvo mínimo macOS (idêntico ao CI)
  sed -i -e "s/MACOSX_DEPLOYMENT_TARGET\=[0-9]*.[0-9]*/MACOSX_DEPLOYMENT_TARGET=${MIN_MACOS}/" build.py
  sed -i -e "s/platform :osx, '.*'/platform :osx, '${MIN_MACOS}'/" flutter/macos/Podfile
  sed -i -e "s/osx_minimum_system_version = \"[0-9]*.[0-9]*\"/osx_minimum_system_version = \"${MIN_MACOS}\"/" Cargo.toml
  sed -i -e "s/MACOSX_DEPLOYMENT_TARGET = [0-9]*.[0-9]*;/MACOSX_DEPLOYMENT_TARGET = ${MIN_MACOS};/" flutter/macos/Runner.xcodeproj/project.pbxproj
  export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS RUSTUP_TOOLCHAIN=$RUST_BUILD
  python3 ./build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit
  package_app
}

# Empacotamento: 1) confere o .app; 2) ZIP (salva o app antes de tudo); 3) DMG via create-dmg
# sem AppleScript/Finder (--skip-jenkins); 4) se falhar, DMG direto com hdiutil.
package_app(){
  set +e; cd "$SRC"; mkdir -p "$OUT"
  APP="$SRC/flutter/build/macos/Build/Products/Release/RustDesk.app"
  [ -d "$APP" ] || { echo "ERRO: app não encontrado em $APP"; exit 1; }
  echo "== verificação do app =="
  BIN="$APP/Contents/MacOS/RustDesk"; archs=$(lipo -archs "$BIN" 2>/dev/null); echo "arquitetura: $archs"
  [[ "$archs" == *arm64* ]] || { echo "ERRO: binário não é arm64"; exit 1; }
  plutil -lint "$APP/Contents/Info.plist" >/dev/null || { echo "ERRO: Info.plist inválido"; exit 1; }
  echo "bundle: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist") v$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
  grep -rlaq "08Remote" "$APP/Contents" && echo "identidade 08 REMOTE: ok" || { echo "ERRO: marca 08Remote ausente no app"; exit 1; }
  [ -f "$APP/Contents/MacOS/service" ] && echo "serviço: ok" || echo "aviso: Contents/MacOS/service ausente"
  du -sh "$APP" | awk '{print "tamanho do app: "$1}'
  echo "== ZIP do app (artefato de segurança) =="
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/08-REMOTE-macOS-ARM64.app.zip" || { echo "ERRO: falha no ZIP"; exit 1; }
  echo "== DMG =="
  DMG="$OUT/08-REMOTE-macOS-ARM64.dmg"; STG="$W/dmg-staging"; rm -rf "$STG" "$DMG"; mkdir -p "$STG"
  ditto "$APP" "$STG/RustDesk.app"
  if create-dmg --skip-jenkins --volname "08 REMOTE" --icon "RustDesk.app" 200 190 --hide-extension "RustDesk.app" --window-size 800 400 --app-drop-link 600 185 "$DMG" "$STG/"; then
    echo "DMG gerado com create-dmg (--skip-jenkins)"
  else
    echo "create-dmg falhou; usando hdiutil (sem Finder)"; rm -f "$DMG"; ln -s /Applications "$STG/Applications"
    hdiutil create -volname "08 REMOTE" -srcfolder "$STG" -fs HFS+ -format UDZO -ov "$DMG" || { echo "ERRO: hdiutil falhou (o ZIP do app está em $OUT)"; exit 1; }
  fi
  hdiutil verify "$DMG" >/dev/null && echo "DMG íntegro." || { echo "ERRO: DMG inválido"; exit 1; }
  MNT=$(mktemp -d); hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null \
    && { [[ "$(lipo -archs "$MNT/RustDesk.app/Contents/MacOS/RustDesk")" == *arm64* ]] && echo "conteúdo do DMG: RustDesk.app arm64 ok"; hdiutil detach "$MNT" -quiet; }
  cd "$OUT"; shasum -a 256 08-REMOTE-macOS-ARM64.dmg 08-REMOTE-macOS-ARM64.app.zip | tee SHA256SUMS-macOS.txt
  shasum -a 256 08-REMOTE-macOS-ARM64.dmg > 08-REMOTE-macOS-ARM64.dmg.sha256
  echo "PRONTO: $DMG"; [ -z "${CI:-}" ] && open "$OUT"; true
}

# Nuvem: limite de 120 min por build. Sem cache do vcpkg, a 1ª execução só compila as dependências
# nativas (o cache é salvo ao terminar com sucesso); a 2ª reaproveita e gera o DMG.
ci(){
  export MB_YES=1; install
  if [ -z "$(ls -A "$ARCHIVES" 2>/dev/null)" ]; then
    paths; set -e; prepare_src; vcpkg_deps
    echo "ETAPA 1/2 CONCLUÍDA: cache do vcpkg pronto. Inicie o build de novo para gerar o DMG."
    mkdir -p "$OUT"; echo "etapa 1/2: cache preparado, sem DMG" > "$OUT/ETAPA-1-CACHE.txt"
  else build; fi
}

case "${1:-diagnose}" in diagnose) diagnose;; install) install;; build) build;; ci) ci;; package) paths; package_app;;
  *) echo "uso: $0 [diagnose|install|build|ci|package]"; exit 2;; esac
