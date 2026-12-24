#!/usr/bin/env bash
#
# build-iso.sh
#
# Gera uma ISO instaladora do OSX-REIMS OS (appliance dedicado) a partir da
# ISO oficial do Ubuntu Server 26.04 LTS (amd64), usando Subiquity autoinstall
# + xorriso.
#
# IMPORTANTE:
#   - Execute este script em um ambiente Linux (Ubuntu 24.04/26.04 ou WSL2)
#     com os pacotes: xorriso, p7zip-full (ou 7z), openssl, python3.
#   - Se voce usar --deb para embutir o pacote oficial OSX-REIMS na ISO,
#     trate a ISO gerada como estritamente de USO PESSOAL (nao redistribua),
#     em respeito a EULA do OSX-REIMS.
#
# Uso:
#   ./scripts/build-iso.sh \
#     --ubuntu-iso ubuntu-26.04-live-server-amd64.iso \
#     --output osx-reims-os-26.04-amd64.iso \
#     [--user reims] \
#     [--password 'sua-senha'] \
#     [--hostname osx-reims-os] \
#     [--display x11|wayland] \
#     [--gpu auto|mesa|nvidia|skip] \
#     [--autostart-vm ID] \
#     [--poweroff-on-vm-exit] \
#     [--deb /caminho/osx-reims_0.6.0_amd64.deb] \
#     [--nested-virt] \
#     [--lock-tty]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

UBUNTU_ISO=""
OUTPUT_ISO=""
APPLIANCE_USER="reims"
APPLIANCE_PASSWORD="${APPLIANCE_PASSWORD:-}"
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
  sed -n '3,26p' "$0" | sed 's/^# \{0,1\}//'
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

if [[ -n "$DEB_PATH" ]]; then
  [[ -f "$DEB_PATH" ]] || die "Arquivo .deb nao encontrado: $DEB_PATH"
fi

for tool in xorriso openssl; do
  command -v "$tool" >/dev/null 2>&1 || die "Ferramenta ausente: $tool (instale com: sudo apt install xorriso p7zip-full openssl)"
done
if ! command -v 7z >/dev/null 2>&1; then
  die "Ferramenta ausente: 7z (instale com: sudo apt install p7zip-full)"
fi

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
SRC="$WORK/iso"
mkdir -p "$SRC"

log "Extraindo ISO base do Ubuntu Server"
7z x -y "$UBUNTU_ISO" -o"$SRC" >/dev/null

# Extrai setores de boot EFI/MBR originais com dd se houver [BOOT]
BOOT_IMG_DIR="$WORK/boot"
mkdir -p "$BOOT_IMG_DIR"
if [[ -d "$SRC/[BOOT]" ]]; then
  mv "$SRC/[BOOT]" "$BOOT_IMG_DIR/"
fi

log "Copiando arquivos do OSX-REIMS OS para dentro da ISO"
mkdir -p "$SRC/reims-os/scripts" "$SRC/reims-os/config" "$SRC/reims-os/deb" "$SRC/nocloud"
cp -a "$PROJECT_DIR/scripts/." "$SRC/reims-os/scripts/"
cp -a "$PROJECT_DIR/config/." "$SRC/reims-os/config/"
chmod +x "$SRC/reims-os/scripts/"*

if [[ -n "$DEB_PATH" ]]; then
  cp -f "$DEB_PATH" "$SRC/reims-os/deb/"
  log "ATENCAO: .deb incluido na ISO. NAO redistribua esta ISO (uso pessoal conforme EULA)."
fi

log "Gerando configuracao Subiquity autoinstall (nocloud)"
cp "$PROJECT_DIR/autoinstall/meta-data" "$SRC/nocloud/meta-data"
export TMPL_HOSTNAME="$HOSTNAME" TMPL_USERNAME="$APPLIANCE_USER" \
       TMPL_PASSWORD_HASH="$PASSWORD_HASH" TMPL_SETUP_FLAGS="$EXTRA_FLAGS"
python3 - "$PROJECT_DIR/autoinstall/user-data.template" "$SRC/nocloud/user-data" <<'PY'
import os, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8") as f:
    text = f.read()
for k, v in {
    "__HOSTNAME__": os.environ["TMPL_HOSTNAME"],
    "__USERNAME__": os.environ["TMPL_USERNAME"],
    "__PASSWORD_HASH__": os.environ["TMPL_PASSWORD_HASH"],
    "__SETUP_FLAGS__": os.environ["TMPL_SETUP_FLAGS"],
}.items():
    text = text.replace(k, v)
with open(dst, "w", encoding="utf-8") as f:
    f.write(text)
PY

# Ajusta GRUB para oferecer entrada automatica do appliance
GRUB_CFG="$SRC/boot/grub/grub.cfg"
if [[ -f "$GRUB_CFG" ]]; then
  log "Atualizando boot/grub/grub.cfg com entrada OSX-REIMS OS"
  sed -i '0,/linux[[:space:]]\+\/casper\/vmlinuz/{s|---|autoinstall ds=nocloud\;s=/cdrom/nocloud/ ---|}' "$GRUB_CFG"
  sed -i 's|Try or Install Ubuntu Server|Instalar OSX-REIMS OS (Appliance Dedicado)|g' "$GRUB_CFG"
fi

log "Construindo ISO bootavel: $OUTPUT_ISO"
OUT_ABS="$(readlink -m -- "$OUTPUT_ISO")"
rm -f "$OUT_ABS"

if [[ -f "$BOOT_IMG_DIR/[BOOT]/1-Boot-NoEmul.img" && -f "$BOOT_IMG_DIR/[BOOT]/2-Boot-NoEmul.img" ]]; then
  xorriso -as mkisofs \
    -r -V "OSX_REIMS_OS" \
    -o "$OUT_ABS" \
    --grub2-mbr "$BOOT_IMG_DIR/[BOOT]/1-Boot-NoEmul.img" \
    -partition_offset 16 \
    --mbr-force-bootable \
    -append_partition 2 28732ac11ff8d211ba4b00a0c93ec93b "$BOOT_IMG_DIR/[BOOT]/2-Boot-NoEmul.img" \
    -appended_part_as_gpt \
    -iso_mbr_part_type a2a0d0ebe5b9334487c068b6b72699c7 \
    -c '/boot.catalog' \
    -b '/boot/grub/i386-pc/eltorito.img' \
    -no-emul-boot -boot-load-size 4 -boot-info-table --grub2-boot-info \
    -eltorito-alt-boot \
    -e '--interval:appended_partition_2:::' \
    -no-emul-boot \
    "$SRC"
else
  # Fallback compativel usando xorriso -indev com replay das opcoes da ISO original
  XORRISO_MAP=(
    -map "$SRC/reims-os" /reims-os
    -map "$SRC/nocloud" /nocloud
  )
  [[ -f "$GRUB_CFG" ]] && XORRISO_MAP+=(-map "$GRUB_CFG" /boot/grub/grub.cfg)
  xorriso -indev "$UBUNTU_ISO" -outdev "$OUT_ABS" \
    -volid "OSX_REIMS_OS" \
    "${XORRISO_MAP[@]}" \
    -boot_image any replay
fi

echo
echo "ISO gerada com sucesso: $OUT_ABS"
echo "Grave em um pendrive com Rufus / Ventoy / dd e de boot no PC alvo."
