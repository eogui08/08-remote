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
# Identidade visual 08 REMOTE (gerada por branding/apply.py). O bundle segue com.carriez.* / RustDesk.app
# de propósito: o motor usa esses nomes para serviço, LaunchAgents e permissões (TCC).
ICNS_SHA="ea6728c71bdcaf1081e52f97a1acf0b2294b97b16a5337c03ac731510b89734f"   # flutter/macos/Runner/AppIcon.icns
MACICON_SHA="3acf0aa70600cb18bd63a4b1a6710e723829e4e8efeb3fb71ff14b522353ac68" # res/mac-icon.png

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
# Validação da personalização ANTES da compilação pesada (falha em segundos, não em 1 h).
# Obs.: "08Remote" tem 8 bytes; no binário ARM64 o LLVM grava essa constante como imediato nas
# instruções, então ela não aparece no .dylib. Por isso a marca é conferida no código-fonte aqui
# e, depois do build, pelo ícone (copiado byte a byte para Contents/Resources).
verify_source(){
  local f=0; cd "$SRC"; echo "== validação da personalização (fonte) =="
  grep -q 'APP_NAME: RwLock<String> = RwLock::new("08Remote"' libs/hbb_common/src/config.rs && echo "  APP_NAME=08Remote: ok" || { echo "  ERRO: APP_NAME não é 08Remote"; f=1; }
  grep -q 'Color(0xFFC9A227)' flutter/lib/common.dart && echo "  cores 08 REMOTE (Dart): ok" || { echo "  ERRO: cores 08 REMOTE ausentes"; f=1; }
  [ "$(shasum -a 256 flutter/macos/Runner/AppIcon.icns | cut -c1-64)" = "$ICNS_SHA" ] && echo "  AppIcon.icns 08 REMOTE: ok" || { echo "  ERRO: AppIcon.icns não é o da marca"; f=1; }
  [ "$(shasum -a 256 res/mac-icon.png | cut -c1-64)" = "$MACICON_SHA" ] && echo "  mac-icon.png 08 REMOTE: ok" || { echo "  ERRO: mac-icon.png não é o da marca"; f=1; }
  grep -q '<string>AppIcon.icns</string>' flutter/macos/Runner/Info.plist && echo "  Info.plist usa AppIcon.icns: ok" || { echo "  ERRO: CFBundleIconFile mudou"; f=1; }
  [ $f -eq 0 ] || { echo "Personalização ausente: build abortado antes da compilação."; exit 1; }
}
vcpkg_deps(){ export VCPKG_ROOT="$VCPKG_DIR"; "$VCPKG_ROOT/vcpkg" install --x-install-root="$VCPKG_ROOT/installed"; }

build(){
  diagnose | tail -1 | grep -q PRONTO || { diagnose; echo "Resolva os itens acima antes do build."; exit 1; }
  paths; mkdir -p "$OUT" "$W"; exec > >(tee "$LOG") 2>&1; set -e
  echo "== build 08 REMOTE macOS ARM64 — log em $LOG =="
  prepare_src; verify_source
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

# Empacotamento: 1) ZIP do app logo após o build, marcado NAO-HOMOLOGADO; 2) verificações (todas
# rodam e são registradas em VERIFICACAO.txt); 3) DMG sem Finder (create-dmg --skip-jenkins,
# fallback hdiutil); 4) só se tudo passar os arquivos recebem o nome final; senão saem com
# NAO-HOMOLOGADO e o script termina com erro (o app nunca é descartado).
package_app(){
  set +e; mkdir -p "$OUT"; local PFX="08-REMOTE-macOS-ARM64" NH="-NAO-HOMOLOGADO" FAILS=() REP="$OUT/VERIFICACAO.txt"
  APP="$SRC/flutter/build/macos/Build/Products/Release/RustDesk.app"
  [ -d "$APP" ] || { echo "ERRO: app não encontrado em $APP" | tee "$REP"; exit 1; }
  # Assinatura EXPERIMENTAL (ad-hoc, sem custo): o build.py copia o "service" para dentro do .app
  # depois do Xcode assinar, o que invalida o selo do bundle (no Apple Silicon o macOS então
  # recusa o app como "danificado"). Reassinar ad-hoc refaz o selo. NÃO é a assinatura definitiva:
  # sem Developer ID + notarização o Gatekeeper ainda pede "Abrir Mesmo Assim" na 1ª execução.
  # Definitiva (futura, exige conta Apple Developer): codesign com Developer ID + hardened runtime
  # + notarytool/staple, como no job oficial (sign-macos-app.sh). Desligar: MB_ADHOC_SIGN=0.
  if [ "${MB_ADHOC_SIGN:-1}" = 1 ]; then
    echo "== assinatura experimental (ad-hoc) =="
    codesign --force --deep --sign - "$APP" && codesign --verify --deep --strict "$APP" \
      && echo "  assinatura: EXPERIMENTAL ad-hoc (não notarizada)" || echo "  [aviso] assinatura ad-hoc falhou"
  fi
  echo "== ZIP imediato do app (diagnóstico) =="
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$PFX$NH.app.zip" && echo "  $PFX$NH.app.zip" || FAILS+=("zip")
  chk(){ if eval "$2" >/dev/null 2>&1; then echo "  [ok] $1"; else echo "  [FALHA] $1"; FAILS+=("$1"); fi; }
  { echo "== verificação do app =="
    BIN="$APP/Contents/MacOS/RustDesk"; PL="$APP/Contents/Info.plist"
    echo "  arquitetura: $(lipo -archs "$BIN" 2>&1)"
    echo "  bundle: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PL" 2>&1) v$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PL" 2>&1)"
    echo "  tamanho: $(du -sh "$APP" | cut -f1)"
    chk "binário arm64" '[[ "$(lipo -archs "$BIN")" == *arm64* ]]'
    chk "Info.plist válido" 'plutil -lint "$PL"'
    chk "versão $VERSION" '[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PL")" = "$VERSION" ]'
    chk "ícone 08 REMOTE (AppIcon.icns idêntico ao da marca)" '[ "$(shasum -a 256 "$APP/Contents/Resources/AppIcon.icns" | cut -c1-64)" = "$ICNS_SHA" ]'
    chk "CFBundleIconFile=AppIcon.icns" '[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$PL")" = "AppIcon.icns" ]'
    chk "App.framework (Flutter) presente" '[ -e "$APP/Contents/Frameworks/App.framework" ]'
    chk "serviço (Contents/MacOS/service)" '[ -f "$APP/Contents/MacOS/service" ]'
  } 2>&1 | tee "$REP"
  FAILS=(); while IFS= read -r l; do FAILS+=("$l"); done < <(grep -o '\[FALHA\] .*' "$REP" | sed 's/\[FALHA\] //'; [ -f "$OUT/$PFX$NH.app.zip" ] || echo zip)
  echo "== DMG =="
  DMG="$OUT/$PFX$NH.dmg"; STG="$W/dmg-staging"; rm -rf "$STG" "$DMG"; mkdir -p "$STG"; ditto "$APP" "$STG/RustDesk.app"
  if create-dmg --skip-jenkins --volname "08 REMOTE" --icon "RustDesk.app" 200 190 --hide-extension "RustDesk.app" --window-size 800 400 --app-drop-link 600 185 "$DMG" "$STG/"; then
    echo "  DMG gerado com create-dmg (--skip-jenkins)"
  else
    echo "  create-dmg falhou; usando hdiutil (sem Finder)"; rm -f "$DMG"; ln -s /Applications "$STG/Applications"
    hdiutil create -volname "08 REMOTE" -srcfolder "$STG" -fs HFS+ -format UDZO -ov "$DMG" || FAILS+=("DMG (hdiutil)")
  fi
  if [ -f "$DMG" ]; then
    hdiutil verify "$DMG" >/dev/null 2>&1 && echo "  [ok] DMG íntegro" || FAILS+=("DMG íntegro")
    MNT=$(mktemp -d); if hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null 2>&1; then
      [[ "$(lipo -archs "$MNT/RustDesk.app/Contents/MacOS/RustDesk" 2>/dev/null)" == *arm64* ]] && echo "  [ok] conteúdo do DMG: RustDesk.app arm64" || FAILS+=("conteúdo do DMG")
      hdiutil detach "$MNT" -quiet; else FAILS+=("montagem do DMG"); fi
  fi
  cd "$OUT"
  if [ ${#FAILS[@]} -eq 0 ]; then
    mv -f "$PFX$NH.app.zip" "$PFX.app.zip"; mv -f "$PFX$NH.dmg" "$PFX.dmg"
    shasum -a 256 "$PFX.dmg" "$PFX.app.zip" | tee SHA256SUMS-macOS.txt; shasum -a 256 "$PFX.dmg" > "$PFX.dmg.sha256"
    echo "HOMOLOGADO" >> "$REP"; echo "PRONTO: $OUT/$PFX.dmg"; [ -z "${CI:-}" ] && open "$OUT"; return 0
  fi
  shasum -a 256 "$PFX$NH".* 2>/dev/null | tee SHA256SUMS-macOS.txt
  printf 'NAO HOMOLOGADO: %s\n' "${FAILS[@]}" | tee -a "$REP"; echo "Artefatos preservados com o sufixo $NH (somente diagnóstico)."; exit 1
}

# Nuvem: limite de 120 min por build. Sem cache do vcpkg, a 1ª execução só compila as dependências
# nativas (o cache é salvo ao terminar com sucesso); a 2ª reaproveita e gera o DMG.
ci(){
  export MB_YES=1; install
  if [ -z "$(ls -A "$ARCHIVES" 2>/dev/null)" ]; then
    paths; set -e; prepare_src; verify_source; vcpkg_deps
    echo "ETAPA 1/2 CONCLUÍDA: cache do vcpkg pronto. Inicie o build de novo para gerar o DMG."
    mkdir -p "$OUT"; echo "etapa 1/2: cache preparado, sem DMG" > "$OUT/ETAPA-1-CACHE.txt"
  else build; fi
}

case "${1:-diagnose}" in diagnose) diagnose;; install) install;; build) build;; ci) ci;; package) paths; package_app;;
  *) echo "uso: $0 [diagnose|install|build|ci|package]"; exit 2;; esac
