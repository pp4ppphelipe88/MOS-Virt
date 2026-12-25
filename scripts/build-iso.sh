#!/usr/bin/env bash
#
# build-iso.sh
#
# Gera uma ISO instaladora do MOS-Virt (OSX-REIMS OS) preservando 100% da
# estrutura original de boot BIOS+UEFI, symlinks, permissoes e squashfs da
# ISO oficial do Ubuntu Server 26.04 LTS (amd64), usando apenas xorriso replay
# (sem extrair/reempacotar a ISO com 7z).
#
# IMPORTANTE:
#   - Execute em ambiente Linux (Ubuntu 24.04/26.04 ou WSL2) com:
#       xorriso, openssl, python3
#   - Se usar --deb para embutir o pacote oficial OSX-REIMS, trate a ISO como
#     estritamente de USO PESSOAL (conforme a EULA do OSX-REIMS).
#
# Uso:
#   ./scripts/build-iso.sh \
#     --ubuntu-iso ubuntu-26.04-live-server-amd64.iso \
#     --output mos-virt-osx-reims-os-26.04-amd64.iso \
#     [--user reims] \
#     [--password 'sua-senha'] \
#     [--hostname osx-reims-os] \
#     [--display x11|wayland] \
#     [--gpu auto|mesa|nvidia|skip] \
#     [--autostart-vm ID] \
#     [--poweroff-on-vm-exit] \
#     [--deb /caminho/osx-reims_0.6.0_amd64.deb] \
#     [--wifi-ssid "NomeDaRede"] \
#     [--nested-virt] \
#     [--lock-tty]
#   (Para senha do Wi-Fi sem expor no CLI, use a env WIFI_PASSWORD.)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

UBUNTU_ISO=""
OUTPUT_ISO=""
APPLIANCE_USER="reims"
APPLIANCE_PASSWORD="${APPLIANCE_PASSWORD:-}"
WIFI_SSID="${WIFI_SSID:-}"
WIFI_PASSWORD="${WIFI_PASSWORD:-}"
HOSTNAME="osx-reims-os"
DISPLAY_MODE="x11"
GPU_MODE="auto"
AUTOSTART_VM_ID=""
POWEROFF_ON_VM_EXIT=0
DEB_PATH=""
NESTED_VIRT=0
LOCK_TTY=0

die() { printf 'ERRO: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

usage() {
  sed -n '3,31p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ubuntu-iso) shift; UBUNTU_ISO="${1:-}"; shift ;;
    --ubuntu-iso=*) UBUNTU_ISO="${1#--ubuntu-iso=}"; shift ;;
    --output|-o) shift; OUTPUT_ISO="${1:-}"; shift ;;
    --output=*) OUTPUT_ISO="${1#--output=}"; shift ;;
    --user) shift; APPLIANCE_USER="${1:-}"; shift ;;
    --user=*) APPLIANCE_USER="${1#--user=}"; shift ;;
    --password) shift; APPLIANCE_PASSWORD="${1:-}"; shift ;;
    --password=*) APPLIANCE_PASSWORD="${1#--password=}"; shift ;;
    --hostname) shift; HOSTNAME="${1:-}"; shift ;;
    --hostname=*) HOSTNAME="${1#--hostname=}"; shift ;;
    --display) shift; DISPLAY_MODE="${1:-}"; shift ;;
    --display=*) DISPLAY_MODE="${1#--display=}"; shift ;;
    --gpu) shift; GPU_MODE="${1:-}"; shift ;;
    --gpu=*) GPU_MODE="${1#--gpu=}"; shift ;;
    --autostart-vm) shift; AUTOSTART_VM_ID="${1:-}"; shift ;;
    --autostart-vm=*) AUTOSTART_VM_ID="${1#--autostart-vm=}"; shift ;;
    --poweroff-on-vm-exit) POWEROFF_ON_VM_EXIT=1; shift ;;
    --deb) shift; DEB_PATH="${1:-}"; shift ;;
    --deb=*) DEB_PATH="${1#--deb=}"; shift ;;
    --wifi-ssid) shift; WIFI_SSID="${1:-}"; shift ;;
    --wifi-ssid=*) WIFI_SSID="${1#--wifi-ssid=}"; shift ;;
    --nested-virt) NESTED_VIRT=1; shift ;;
    --lock-tty) LOCK_TTY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Opcao desconhecida: $1 (use --help)" ;;
  esac
done

[[ -n "$UBUNTU_ISO" && -f "$UBUNTU_ISO" ]] || die "Informe uma ISO valida com --ubuntu-iso."
[[ -n "$OUTPUT_ISO" ]] || die "Informe o caminho de saida com --output."
[[ "$APPLIANCE_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Usuario invalido: '$APPLIANCE_USER'."
case "$DISPLAY_MODE" in x11|wayland) ;; *) die "--display deve ser x11 ou wayland." ;; esac
case "$GPU_MODE" in auto|mesa|nvidia|skip) ;; *) die "--gpu deve ser auto, mesa, nvidia ou skip." ;; esac
if [[ -n "$AUTOSTART_VM_ID" && ! "$AUTOSTART_VM_ID" =~ ^[0-9]+$ ]]; then
  die "--autostart-vm exige um ID numerico (recebido: '$AUTOSTART_VM_ID')."
fi
if [[ -n "$DEB_PATH" && ! -f "$DEB_PATH" ]]; then
  die "Arquivo .deb nao encontrado: $DEB_PATH"
fi

for tool in xorriso openssl python3; do
  command -v "$tool" >/dev/null 2>&1 || die "Ferramenta ausente: $tool (instale com: sudo apt install xorriso openssl python3)"
done

if [[ -z "$APPLIANCE_PASSWORD" ]]; then
  read -r -s -p "Defina a senha para o usuario '${APPLIANCE_USER}' na ISO: " APPLIANCE_PASSWORD
  echo
  [[ -n "$APPLIANCE_PASSWORD" ]] || die "A senha nao pode ficar vazia."
fi

PASSWORD_HASH="$(printf '%s' "$APPLIANCE_PASSWORD" | openssl passwd -6 -stdin)"

EXTRA_FLAGS="--display ${DISPLAY_MODE} --gpu ${GPU_MODE}"
[[ -n "$AUTOSTART_VM_ID" ]] && EXTRA_FLAGS+=" --autostart-vm ${AUTOSTART_VM_ID}"
[[ $POWEROFF_ON_VM_EXIT -eq 1 ]] && EXTRA_FLAGS+=" --poweroff-on-vm-exit"
[[ $NESTED_VIRT -eq 1 ]] && EXTRA_FLAGS+=" --nested-virt"
[[ $LOCK_TTY -eq 1 ]] && EXTRA_FLAGS+=" --lock-tty"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

OVERLAY="$WORK/overlay"
mkdir -p "$OVERLAY/reims-os/scripts" "$OVERLAY/reims-os/config" "$OVERLAY/reims-os/deb" "$OVERLAY/nocloud"

log "Preparando arquivos do MOS-Virt / OSX-REIMS OS"
cp -a "$PROJECT_DIR/scripts/." "$OVERLAY/reims-os/scripts/"
cp -a "$PROJECT_DIR/config/." "$OVERLAY/reims-os/config/"
chmod 0755 "$OVERLAY/reims-os/scripts/"*

cat > "$OVERLAY/reims-os/install.conf" <<EOF
# Gerado por build-iso.sh
INSTALL_USER="${APPLIANCE_USER}"
SETUP_FLAGS="${EXTRA_FLAGS}"
EOF

if [[ -n "$WIFI_SSID" ]]; then
  log "Incluindo configuracao Wi-Fi pre-definida para o primeiro boot: ${WIFI_SSID}"
  {
    printf 'WIFI_SSID=%q\n' "$WIFI_SSID"
    printf 'WIFI_PASSWORD=%q\n' "$WIFI_PASSWORD"
  } > "$OVERLAY/reims-os/wifi.conf"
  chmod 0600 "$OVERLAY/reims-os/wifi.conf"
fi

if [[ -n "$DEB_PATH" ]]; then
  cp -f "$DEB_PATH" "$OVERLAY/reims-os/deb/"
  log "ATENCAO: .deb incluido na ISO. NAO redistribua esta ISO (uso pessoal conforme EULA)."
fi

log "Gerando configuracao Subiquity autoinstall (100% offline-safe)"
cp "$PROJECT_DIR/autoinstall/meta-data" "$OVERLAY/nocloud/meta-data"
export TMPL_HOSTNAME="$HOSTNAME" TMPL_USERNAME="$APPLIANCE_USER" TMPL_PASSWORD_HASH="$PASSWORD_HASH"
python3 - "$PROJECT_DIR/autoinstall/user-data.template" "$OVERLAY/nocloud/user-data" <<'PY'
import os, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    text = f.read()
for k, v in {
    "__HOSTNAME__": os.environ["TMPL_HOSTNAME"],
    "__USERNAME__": os.environ["TMPL_USERNAME"],
    "__PASSWORD_HASH__": os.environ["TMPL_PASSWORD_HASH"],
}.items():
    text = text.replace(k, v)
with open(dst, "w", encoding="utf-8") as f:
    f.write(text)
PY

log "Extraindo e ajustando /boot/grub/grub.cfg da ISO original"
GRUB_CFG="$WORK/grub.cfg"
xorriso -osirrox on -indev "$UBUNTU_ISO" -extract /boot/grub/grub.cfg "$GRUB_CFG" >/dev/null
chmod u+w "$GRUB_CFG"

python3 - "$GRUB_CFG" <<'PY'
import re, sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

# Descobre os caminhos reais do kernel/initrd da ISO oficial
m_linux = re.search(r'^\s*linux\s+(/casper/\S+)', text, re.MULTILINE)
m_initrd = re.search(r'^\s*initrd\s+(/casper/\S+)', text, re.MULTILINE)
kernel = m_linux.group(1) if m_linux else "/casper/vmlinuz"
initrd = m_initrd.group(1) if m_initrd else "/casper/initrd"

custom_entries = f'''
menuentry "MOS-Virt / OSX-REIMS OS (Instalacao Automatica)" {{
\tset gfxpayload=keep
\tlinux\t{kernel} autoinstall "ds=nocloud;s=/cdrom/nocloud/" ---
\tinitrd\t{initrd}
}}
menuentry "MOS-Virt / OSX-REIMS OS (Automatica - Safe Graphics)" {{
\tset gfxpayload=keep
\tlinux\t{kernel} nomodeset autoinstall "ds=nocloud;s=/cdrom/nocloud/" ---
\tinitrd\t{initrd}
}}
'''

# Insere as entradas do MOS-Virt antes do primeiro menuentry, mantendo as
# entradas originais do Ubuntu Server logo abaixo (modo manual / seguro).
idx = text.find("menuentry ")
if idx != -1:
    text = text[:idx] + custom_entries + "\n" + text[idx:]
else:
    text = text + "\n" + custom_entries

# Define timeout de 15s para dar tempo de escolher Automatica ou Manual
if re.search(r'^set timeout=', text, re.MULTILINE):
    text = re.sub(r'^set timeout=.*$', 'set timeout=15', text, count=1, flags=re.MULTILINE)
else:
    text = "set timeout=15\n" + text

with open(path, "w", encoding="utf-8") as f:
    f.write(text)

print(f"grub.cfg atualizado: kernel={kernel} initrd={initrd}")
PY

# Tambem atualiza /boot/grub/loopback.cfg se ele tiver entradas proprias (usado por Ventoy/GRUB2 loopback)
LOOPBACK_ARGS=()
LOOPBACK_CFG="$WORK/loopback.cfg"
if xorriso -osirrox on -indev "$UBUNTU_ISO" -extract /boot/grub/loopback.cfg "$LOOPBACK_CFG" >/dev/null 2>&1; then
  chmod u+w "$LOOPBACK_CFG"
  if grep -q '^menuentry ' "$LOOPBACK_CFG" || grep -q '^[[:space:]]*menuentry ' "$LOOPBACK_CFG"; then
    python3 - "$LOOPBACK_CFG" <<'PY'
import re, sys
path = sys.argv[1]
text = open(path, "r", encoding="utf-8").read()
m_linux = re.search(r'^(\s*linux\s+/casper/\S+[^\n]*?)(\s*---)', text, re.MULTILINE)
m_initrd = re.search(r'^\s*initrd\s+(/casper/\S+)', text, re.MULTILINE)
if m_linux:
    initrd = m_initrd.group(1) if m_initrd else "/casper/initrd"
    block = f'''
menuentry "MOS-Virt / OSX-REIMS OS (Instalacao Automatica - Ventoy)" {{
\tset gfxpayload=keep
\t{m_linux.group(1).strip()} autoinstall "ds=nocloud;s=/cdrom/nocloud/" ---
\tinitrd\t{initrd}
}}
'''
    idx = text.find("menuentry ")
    if idx != -1:
        text = text[:idx] + block + "\n" + text[idx:]
        open(path, "w", encoding="utf-8").write(text)
        print("loopback.cfg atualizado para Ventoy")
PY
    LOOPBACK_ARGS=(-map "$LOOPBACK_CFG" /boot/grub/loopback.cfg)
  fi
fi

log "Gerando ISO bootavel com xorriso replay (preserva MBR/UEFI/squashfs originais)"
OUT_ABS="$(readlink -m -- "$OUTPUT_ISO")"
rm -f "$OUT_ABS"

xorriso \
  -indev "$UBUNTU_ISO" \
  -outdev "$OUT_ABS" \
  -volid "MOS_VIRT_OS" \
  -map "$OVERLAY/reims-os" /reims-os \
  -map "$OVERLAY/nocloud" /nocloud \
  -map "$GRUB_CFG" /boot/grub/grub.cfg \
  "${LOOPBACK_ARGS[@]}" \
  -boot_image any replay

log "Verificando integridade basica da ISO gerada"
xorriso -indev "$OUT_ABS" -report_el_torito plain -ls / -- -ls /nocloud -- -ls /reims-os --

echo
echo "ISO gerada com sucesso: $OUT_ABS"
echo "Dica: grave em modo DD no Rufus (ou usando dd/BalenaEtcher)."
echo "      Se o disco ja tiver particoes antigas, limpe-o antes de instalar."
