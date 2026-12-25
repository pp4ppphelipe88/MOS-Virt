#!/usr/bin/env bash
#
# setup-appliance.sh
#
# Integra o OSX-REIMS diretamente ao Ubuntu Server 26.04 LTS (amd64) como um
# sistema Linux dedicado (OSX-REIMS OS):
#   - Boot silencioso e integrado (GRUB + tema Plymouth "OSX-REIMS OS")
#   - Sessao grafica nativa gerenciada pelo systemd (osx-reims-os-session.service)
#   - Sem desktop Linux, sem prompt de login, sem menu intermediario
#   - Desligamento ACPI gracioso das VMs macOS via QMP ao desligar o PC
#   - Polkit + logind configurados para controle de energia do appliance
#
# Este script NAO contem, modifica ou redistribui o OSX-REIMS: voce fornece
# o seu proprio arquivo .deb oficial com --deb (ou instala depois).
#
# Uso:
#   sudo ./scripts/setup-appliance.sh [opcoes]
#
# Opcoes:
#   --user NOME             Usuario operador do sistema (padrao: reims)
#   --deb CAMINHO           Caminho para osx-reims_<versao>_amd64.deb local
#   --display x11|wayland   Servidor grafico (padrao: x11)
#   --gpu auto|mesa|nvidia|skip
#                           Instalacao de drivers Vulkan (padrao: auto)
#   --autostart-vm ID       Abre direto a VM macOS <ID> ao ligar o PC
#   --poweroff-on-vm-exit   Desliga o PC quando a VM autostart for desligada
#   --nested-virt           Ativa virtualizacao aninhada (nested=1) no KVM
#   --no-usb-passthrough    Desativa passthrough USB automatico para a VM macOS
#   --lock-tty              Desativa o console administrativo no tty2
#   --no-plymouth           Nao instala/ativa o tema de boot Plymouth
#   --no-grub-branding      Nao altera /etc/default/grub.d
#   --keep-bloat            Nao remove snapd/cloud-init/apport/multipathd
#   --no-passwordless-net   Nao cria regra sudoers para osx-reims-net
#   --skip-apt-upgrade      Nao roda apt full-upgrade antes da instalacao
#   --yes                   Nao pede confirmacao interativa
#   -h, --help              Mostra esta ajuda
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APPLIANCE_USER="reims"
DEB_PATH=""
DISPLAY_MODE="x11"
GPU_MODE="auto"
AUTOSTART_VM_ID=""
POWEROFF_ON_VM_EXIT=0
AUTO_USB_PASSTHROUGH=1
NESTED_VIRT=0
LOCK_TTY=0
USE_PLYMOUTH=1
USE_GRUB_BRANDING=1
DEBLOAT=1
PASSWORDLESS_NET=1
DO_UPGRADE=1
ASSUME_YES=0

log()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf 'AVISO: %s\n' "$*" >&2; }
die()  { printf 'ERRO: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '3,37p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) shift; APPLIANCE_USER="${1:-}"; [[ -n "$APPLIANCE_USER" ]] || die "--user exige um nome"; shift ;;
    --user=*) APPLIANCE_USER="${1#--user=}"; shift ;;
    --deb) shift; DEB_PATH="${1:-}"; [[ -n "$DEB_PATH" ]] || die "--deb exige um caminho"; shift ;;
    --deb=*) DEB_PATH="${1#--deb=}"; shift ;;
    --display) shift; DISPLAY_MODE="${1:-}"; shift ;;
    --display=*) DISPLAY_MODE="${1#--display=}"; shift ;;
    --gpu) shift; GPU_MODE="${1:-}"; shift ;;
    --gpu=*) GPU_MODE="${1#--gpu=}"; shift ;;
    --autostart-vm) shift; AUTOSTART_VM_ID="${1:-}"; shift ;;
    --autostart-vm=*) AUTOSTART_VM_ID="${1#--autostart-vm=}"; shift ;;
    --poweroff-on-vm-exit) POWEROFF_ON_VM_EXIT=1; shift ;;
    --no-usb-passthrough) AUTO_USB_PASSTHROUGH=0; shift ;;
    --nested-virt) NESTED_VIRT=1; shift ;;
    --lock-tty) LOCK_TTY=1; shift ;;
    --no-plymouth) USE_PLYMOUTH=0; shift ;;
    --no-grub-branding) USE_GRUB_BRANDING=0; shift ;;
    --keep-bloat) DEBLOAT=0; shift ;;
    --no-passwordless-net) PASSWORDLESS_NET=0; shift ;;
    --skip-apt-upgrade) DO_UPGRADE=0; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Opcao desconhecida: $1 (use --help)" ;;
  esac
done

# --- Validacoes iniciais ------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Execute como root (sudo)."
[[ "$(dpkg --print-architecture)" == "amd64" ]] || die "Apenas amd64 (x86_64) e suportado."
[[ "$APPLIANCE_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Nome de usuario invalido: '$APPLIANCE_USER'."
[[ "$APPLIANCE_USER" != "root" ]] || die "Nao use 'root' como usuario da sessao."
case "$DISPLAY_MODE" in x11|wayland) ;; *) die "--display deve ser x11 ou wayland (recebido: $DISPLAY_MODE)." ;; esac
case "$GPU_MODE" in auto|mesa|nvidia|skip) ;; *) die "--gpu deve ser auto, mesa, nvidia ou skip." ;; esac
if [[ -n "$AUTOSTART_VM_ID" && ! "$AUTOSTART_VM_ID" =~ ^[0-9]+$ ]]; then
  die "--autostart-vm exige um ID numerico (recebido: '$AUTOSTART_VM_ID')."
fi

if [[ -n "$DEB_PATH" ]]; then
  [[ -f "$DEB_PATH" ]] || die "Arquivo .deb nao encontrado: $DEB_PATH"
  DEB_PATH="$(readlink -f -- "$DEB_PATH")"
fi

if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  if [[ "${ID:-}" != "ubuntu" ]]; then
    warn "Sistema detectado: ${PRETTY_NAME:-desconhecido}. Este script foi projetado para Ubuntu 26.04 LTS."
  elif [[ "${VERSION_ID:-}" != "26.04" ]]; then
    warn "Versao Ubuntu detectada: ${VERSION_ID:-?}. O OSX-REIMS tem como alvo o Ubuntu 26.04 LTS."
  fi
fi

if ! grep -qE '(vmx|svm)' /proc/cpuinfo 2>/dev/null; then
  warn "Flags de virtualizacao (vmx/svm) nao encontradas em /proc/cpuinfo. Habilite Intel VT-x ou AMD-V na BIOS/UEFI."
fi

if [[ $ASSUME_YES -eq 0 ]]; then
  cat <<EOF

Configuracao selecionada:
  Usuario sessao     : $APPLIANCE_USER
  Servidor grafico   : $DISPLAY_MODE $([[ "$DISPLAY_MODE" == "x11" ]] && echo "(recomendado: sem popup de atalhos)" || echo "(experimental: Cage + Foot)")
  Driver GPU         : $GPU_MODE
  Pacote .deb        : ${DEB_PATH:-"(nao informado; sera detectado/instalado depois)"}
  Autostart VM       : ${AUTOSTART_VM_ID:-"(abre direto no console OSX-REIMS)"}
  Poweroff ao sair VM: $([[ $POWEROFF_ON_VM_EXIT -eq 1 ]] && echo "sim" || echo "nao")
  Boot Plymouth      : $([[ $USE_PLYMOUTH -eq 1 ]] && echo "sim (OSX-REIMS OS)" || echo "nao")
  GRUB silencioso    : $([[ $USE_GRUB_BRANDING -eq 1 ]] && echo "sim" || echo "nao")
  Nested KVM         : $([[ $NESTED_VIRT -eq 1 ]] && echo "sim" || echo "nao")
  Lock tty2          : $([[ $LOCK_TTY -eq 1 ]] && echo "sim" || echo "nao (Ctrl+Alt+F2 disponivel)")
  Enxugar SO         : $([[ $DEBLOAT -eq 1 ]] && echo "sim (remove snapd, cloud-init, multipathd, apport)" || echo "nao")

EOF
  read -r -p "Continuar e integrar este sistema como OSX-REIMS OS? [s/N] " resp
  [[ "$resp" =~ ^[sSyY]$ ]] || { info "Cancelado."; exit 0; }
fi

export DEBIAN_FRONTEND=noninteractive

# --- 1. Usuario operador ------------------------------------------------------
log "Configurando usuario operador '$APPLIANCE_USER'"
if ! id -u "$APPLIANCE_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash -G sudo "$APPLIANCE_USER"
  info "Usuario '$APPLIANCE_USER' criado. Defina uma senha com: sudo passwd $APPLIANCE_USER"
fi

for grp in kvm video render audio input netdev plugdev dialout; do
  getent group "$grp" >/dev/null 2>&1 || groupadd -r "$grp"
  usermod -aG "$grp" "$APPLIANCE_USER"
done

APPLIANCE_HOME="$(getent passwd "$APPLIANCE_USER" | cut -d: -f6)"
[[ -d "$APPLIANCE_HOME" ]] || die "Home do usuario '$APPLIANCE_USER' nao encontrada: $APPLIANCE_HOME"

# --- 2. Atualizacao do sistema base -------------------------------------------
log "Atualizando indices APT"
apt-get update
if [[ $DO_UPGRADE -eq 1 ]]; then
  log "Aplicando atualizacoes de seguranca e kernel"
  apt-get full-upgrade -y
fi

# --- 3. Enxugamento opcional --------------------------------------------------
if [[ $DEBLOAT -eq 1 ]]; then
  log "Removendo pacotes e servicos desnecessarios"
  for svc in snapd.service snapd.socket apport.service whoopsie.service \
             multipathd.service ModemManager.service bluetooth.service cups.service; do
    systemctl disable --now "$svc" >/dev/null 2>&1 || true
  done
  apt-get purge -y \
    snapd apport whoopsie popularity-contest ubuntu-report \
    multipath-tools cloud-init-base cloud-init modemmanager \
    >/dev/null 2>&1 || true
  rm -rf /etc/cloud /var/lib/cloud 2>/dev/null || true
  apt-get autoremove -y >/dev/null 2>&1 || true
fi

# --- 4. Base grafica minima, audio PipeWire, Vulkan e Plymouth ----------------
log "Instalando base grafica minima ($DISPLAY_MODE), audio PipeWire e integracao de sistema"
COMMON_PKGS=(
  bash sudo coreutils util-linux pciutils iproute2 networkd-dispatcher
  curl ca-certificates less python3 procps locales openssh-server
  dbus-user-session libnotify-bin polkitd
  pipewire pipewire-pulse wireplumber libspa-0.2-bluetooth-
  libvulkan1 vulkan-tools mesa-vulkan-drivers
  linux-firmware
  fonts-dejavu-core fonts-liberation
  # Rede e Wi-Fi interativo (NetworkManager/nmtui e suportado pelo osx-reims-net)
  network-manager wpasupplicant iw rfkill
  # Deteccao e montagem automatica de pendrives, HDs externos e perifericos USB
  udisks2 usbutils dosfstools exfatprogs ntfs-3g e2fsprogs
  usb-modeswitch libmtp-runtime
  # libusb para o QEMU do Reims vGPU compilar com suporte a passthrough (usb-host)
  libusb-1.0-0 libusb-1.0-0-dev
)

if [[ $USE_PLYMOUTH -eq 1 ]]; then
  COMMON_PKGS+=(plymouth plymouth-label plymouth-themes)
fi

if [[ "$DISPLAY_MODE" == "x11" ]]; then
  GRAPHICS_PKGS=(
    xserver-xorg-core
    xserver-xorg-input-libinput
    xserver-xorg-video-amdgpu
    xserver-xorg-video-ati
    xserver-xorg-video-intel
    xserver-xorg-video-fbdev
    xserver-xorg-video-vesa
    xinit
    openbox
    xterm
    x11-xserver-utils
    unclutter-xfixes
    dbus-x11
    dunst
  )
else
  GRAPHICS_PKGS=(
    cage
    foot
    seatd
    xwayland
    mako-notifier
  )
fi

apt-get install -y --no-install-recommends "${COMMON_PKGS[@]}" "${GRAPHICS_PKGS[@]}"
# Suporte opcional a HFS/HFS+ (caso o repositorio universe esteja ativo)
apt-get install -y --no-install-recommends hfsprogs >/dev/null 2>&1 || true

if [[ "$DISPLAY_MODE" == "x11" ]]; then
  update-alternatives --set x-terminal-emulator /usr/bin/xterm >/dev/null 2>&1 || true
  if [[ -d /etc/X11 ]]; then
    cat > /etc/X11/Xwrapper.config <<'EOF'
# Gerenciado pelo OSX-REIMS OS: permite sessao X11 integrada sem login manual
allowed_users=console
needs_root_rights=auto
EOF
  fi
else
  usermod -aG seat "$APPLIANCE_USER" >/dev/null 2>&1 || true
  systemctl enable --now seatd.service >/dev/null 2>&1 || true
fi

# Gera locale pt_BR.UTF-8 com seguranca (apos a instalacao offline em en_US.UTF-8)
if command -v locale-gen >/dev/null 2>&1; then
  sed -i 's/^# *pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' /etc/locale.gen 2>/dev/null || true
  locale-gen pt_BR.UTF-8 >/dev/null 2>&1 || true
fi

# Ativa NetworkManager para gerenciamento facil de Wi-Fi e Ethernet
log "Configurando NetworkManager (Wi-Fi + Ethernet)"
rfkill unblock wifi >/dev/null 2>&1 || true
mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/10-mos-virt-managed.conf <<'EOF'
[ifupdown]
managed=true

[device]
wifi.scan-rand-mac-address=no
EOF
if [[ -d /etc/netplan ]]; then
  cat > /etc/netplan/01-mos-virt-nm.yaml <<'EOF'
network:
  version: 2
  renderer: NetworkManager
EOF
  chmod 0600 /etc/netplan/01-mos-virt-nm.yaml
fi
systemctl enable --now NetworkManager.service >/dev/null 2>&1 || true
netplan apply >/dev/null 2>&1 || true

# Conecta no Wi-Fi pre-configurado pela ISO (se houver /opt/osx-reims-os/wifi.conf)
if [[ -r /opt/osx-reims-os/wifi.conf ]] && command -v nmcli >/dev/null 2>&1; then
  # shellcheck disable=SC1091
  . /opt/osx-reims-os/wifi.conf
  if [[ -n "${WIFI_SSID:-}" ]]; then
    info "Aplicando rede Wi-Fi pre-configurada: ${WIFI_SSID}"
    rm -f /etc/netplan/60-mos-virt-wifi.yaml
    netplan apply >/dev/null 2>&1 || true
    if [[ -n "${WIFI_PASSWORD:-}" ]]; then
      nmcli dev wifi connect "$WIFI_SSID" password "$WIFI_PASSWORD" >/dev/null 2>&1 \
        && rm -f /opt/osx-reims-os/wifi.conf || true
    else
      nmcli dev wifi connect "$WIFI_SSID" >/dev/null 2>&1 \
        && rm -f /opt/osx-reims-os/wifi.conf || true
    fi
  fi
fi

# --- 5. Driver Vulkan / GPU ---------------------------------------------------
detect_and_install_gpu() {
  local mode="$1" has_nvidia=0
  if command -v lspci >/dev/null 2>&1 && lspci | grep -iE 'vga|3d|display' | grep -iq 'nvidia'; then
    has_nvidia=1
  fi

  case "$mode" in
    skip)
      info "Instalacao de driver GPU ignorada (--gpu skip)."
      ;;
    mesa)
      info "Mesa Vulkan instalado (Intel/AMD)."
      ;;
    nvidia)
      log "Instalando driver NVIDIA completo (Vulkan + libcuda.so.1)"
      apt-get install -y ubuntu-drivers-common
      ubuntu-drivers install
      ;;
    auto)
      if [[ $has_nvidia -eq 1 ]]; then
        log "GPU NVIDIA detectada: instalando driver proprietario completo (Vulkan + libcuda.so.1)"
        apt-get install -y ubuntu-drivers-common
        ubuntu-drivers install || warn "Falha ao instalar driver NVIDIA. Desative o Secure Boot se ativo e rode 'sudo ubuntu-drivers install'."
      else
        info "GPU Intel/AMD (ou virtual) detectada: usando Mesa Vulkan."
      fi
      ;;
  esac
}
detect_and_install_gpu "$GPU_MODE"

# --- 6. Pacote OSX-REIMS (fornecido localmente pelo usuario) ------------------
if [[ -n "$DEB_PATH" ]]; then
  log "Instalando OSX-REIMS a partir de $DEB_PATH"
  apt-get install -y "$DEB_PATH"
else
  warn "Nenhum --deb fornecido. A sessao integrada detectara um .deb em pendrive ou via:"
  warn "  sudo reims-os-ctl install-deb ./osx-reims_<versao>_amd64.deb"
fi

# --- 7. Ajustes de kernel / KVM / memoria -------------------------------------
log "Aplicando ajustes de kernel para KVM e Reims vGPU"
mkdir -p /etc/modprobe.d /etc/sysctl.d

if [[ ! -f /etc/modprobe.d/osx-reims-kvm.conf ]]; then
  cat > /etc/modprobe.d/osx-reims-kvm.conf <<'EOF'
# Fallback OSX-REIMS OS (macOS le MSRs nao emulados pelo KVM)
options kvm ignore_msrs=1 report_ignored_msrs=0
EOF
fi

if [[ ! -f /etc/sysctl.d/60-osx-reims.conf ]]; then
  cat > /etc/sysctl.d/60-osx-reims.conf <<'EOF'
# Fallback OSX-REIMS OS (Reims vGPU mapeia memoria em muitos blocos)
vm.max_map_count = 4194304
EOF
fi

if [[ $NESTED_VIRT -eq 1 ]]; then
  install -m 0644 "$PROJECT_DIR/config/modprobe.d/reims-os-kvm-nested.conf" /etc/modprobe.d/reims-os-kvm-nested.conf
fi

sysctl --system >/dev/null 2>&1 || true

# --- 8. Politica de energia (systemd-logind + Polkit + shutdown gracioso) -----
log "Integrando politicas de energia e desligamento gracioso de VMs"
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true

mkdir -p /etc/systemd/logind.conf.d
install -m 0644 "$PROJECT_DIR/config/systemd/logind-appliance.conf" \
  /etc/systemd/logind.conf.d/60-osx-reims-os.conf

# Regra Polkit para o operador reiniciar/desligar sem senha
mkdir -p /etc/polkit-1/rules.d
sed "s/__APPLIANCE_GROUP__/${APPLIANCE_USER}/g" \
  "$PROJECT_DIR/config/polkit/50-osx-reims-os.rules" \
  > /etc/polkit-1/rules.d/50-osx-reims-os.rules
chmod 0644 /etc/polkit-1/rules.d/50-osx-reims-os.rules

# Script e servico que enviam ACPI system_powerdown via QMP antes do shutdown
install -m 0755 "$SCRIPT_DIR/reims-vm-shutdown" /usr/local/bin/reims-vm-shutdown
install -m 0644 "$PROJECT_DIR/config/systemd/reims-vm-shutdown.service" \
  /etc/systemd/system/reims-vm-shutdown.service

# Deteccao e montagem automatica de USB (pendrives, HDs externos, perifericos)
log "Configurando deteccao e montagem automatica de dispositivos USB"
install -m 0755 "$SCRIPT_DIR/reims-usb-handler" /usr/local/bin/reims-usb-handler
install -m 0644 "$PROJECT_DIR/config/systemd/reims-usb-mount@.service" \
  /etc/systemd/system/reims-usb-mount@.service
install -d -m 0755 /etc/udev/rules.d
install -m 0644 "$PROJECT_DIR/config/udev/99-osx-reims-usb.rules" \
  /etc/udev/rules.d/99-osx-reims-usb.rules

# --- 9. Identidade visual (Plymouth, GRUB, issue/motd) ------------------------
# Mantem ID=ubuntu e VERSION_ID=26.04 intactos em /etc/os-release para que apt,
# ubuntu-drivers e osx-reims doctor continuem reconhecendo Ubuntu 26.04 LTS.
cat > /etc/issue <<'EOF'
OSX-REIMS OS (\n \l)

EOF

if [[ -d /etc/update-motd.d ]]; then
  cat > /etc/motd <<'EOF'
OSX-REIMS OS - Console de manutencao. Use `reims-os-ctl status` para diagnostico.
EOF
fi

if [[ $USE_PLYMOUTH -eq 1 ]]; then
  log "Instalando tema de boot Plymouth (OSX-REIMS OS)"
  PLY_DIR="/usr/share/plymouth/themes/osx-reims-os"
  install -d -m 0755 "$PLY_DIR"
  install -m 0644 "$PROJECT_DIR/config/plymouth/osx-reims-os.plymouth" "$PLY_DIR/osx-reims-os.plymouth"
  install -m 0644 "$PROJECT_DIR/config/plymouth/osx-reims-os.script" "$PLY_DIR/osx-reims-os.script"
  update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth \
    "$PLY_DIR/osx-reims-os.plymouth" 200 >/dev/null 2>&1 || true
  update-alternatives --set default.plymouth "$PLY_DIR/osx-reims-os.plymouth" >/dev/null 2>&1 || true
  update-initramfs -u >/dev/null 2>&1 || warn "Nao foi possivel atualizar o initramfs para o Plymouth."
fi

if [[ $USE_GRUB_BRANDING -eq 1 && -d /etc/default ]]; then
  log "Configurando GRUB silencioso e integrado (OSX-REIMS OS)"
  mkdir -p /etc/default/grub.d
  install -m 0644 "$PROJECT_DIR/config/grub/99-osx-reims-os.cfg" /etc/default/grub.d/99-osx-reims-os.cfg
  if command -v update-grub >/dev/null 2>&1; then
    update-grub >/dev/null 2>&1 || warn "Nao foi possivel executar update-grub."
  fi
fi

# --- 10. Scripts, configuracoes e sessao grafica nativa -----------------------
log "Instalando sessao integrada OSX-REIMS OS e utilitario reims-os-ctl"
install -d -m 0755 /etc/osx-reims-os
cat > /etc/osx-reims-os/appliance.conf <<EOF
# Configuracao integrada do OSX-REIMS OS
APPLIANCE_USER="${APPLIANCE_USER}"
DISPLAY_MODE="${DISPLAY_MODE}"
AUTOSTART_VM_ID="${AUTOSTART_VM_ID}"
POWEROFF_ON_VM_EXIT=${POWEROFF_ON_VM_EXIT}
AUTO_USB_PASSTHROUGH=${AUTO_USB_PASSTHROUGH}
AUTO_USB_PASSTHROUGH_HID=0
EOF
chmod 0644 /etc/osx-reims-os/appliance.conf

if [[ ! -f /etc/osx-reims-os/usb-ignore.list ]]; then
  cat > /etc/osx-reims-os/usb-ignore.list <<'EOF'
# Lista de dispositivos USB que NUNCA devem ser passados automaticamente para a VM macOS.
# Um VID:PID por linha (descubra com: lsusb). Exemplo:
# 0bda:8812  # Adaptador Wi-Fi USB do host
EOF
  chmod 0644 /etc/osx-reims-os/usb-ignore.list
fi

install -m 0755 "$SCRIPT_DIR/reims-os-ctl" /usr/local/bin/reims-os-ctl
install -m 0755 "$SCRIPT_DIR/reims-display-launch" /usr/local/bin/reims-display-launch
install -m 0755 "$SCRIPT_DIR/reims-kiosk-session" /usr/local/bin/reims-kiosk-session

if [[ "$DISPLAY_MODE" == "x11" ]]; then
  install -d -m 0755 /etc/X11/xorg.conf.d
  install -m 0644 "$PROJECT_DIR/config/x11/10-monitor-nodpms.conf" /etc/X11/xorg.conf.d/10-monitor-nodpms.conf

  install -d -m 0755 -o "$APPLIANCE_USER" -g "$APPLIANCE_USER" "$APPLIANCE_HOME/.config/openbox"
  install -m 0644 -o "$APPLIANCE_USER" -g "$APPLIANCE_USER" "$PROJECT_DIR/config/openbox/rc.xml" "$APPLIANCE_HOME/.config/openbox/rc.xml"
  install -m 0755 -o "$APPLIANCE_USER" -g "$APPLIANCE_USER" "$PROJECT_DIR/config/openbox/autostart" "$APPLIANCE_HOME/.config/openbox/autostart"

  cat > "$APPLIANCE_HOME/.xinitrc" <<'EOF'
#!/bin/sh
export XDG_SESSION_TYPE=x11
exec dbus-run-session -- openbox-session
EOF
  chown "$APPLIANCE_USER:$APPLIANCE_USER" "$APPLIANCE_HOME/.xinitrc"
  chmod 0755 "$APPLIANCE_HOME/.xinitrc"
fi

cat > "$APPLIANCE_HOME/.Xresources" <<'EOF'
XTerm*background: #0d1117
XTerm*foreground: #e6edf3
XTerm*cursorColor: #58a6ff
XTerm*faceName: DejaVu Sans Mono
XTerm*faceSize: 12
XTerm*scrollBar: false
XTerm*selectToClipboard: true
XTerm*utf8: 1
XTerm*locale: true
XTerm*termName: xterm-256color
EOF
chown "$APPLIANCE_USER:$APPLIANCE_USER" "$APPLIANCE_HOME/.Xresources"
chmod 0644 "$APPLIANCE_HOME/.Xresources"

# Remove bloco legado de .bash_profile se existir (agora a sessao e um servico systemd nativo)
if [[ -f "$APPLIANCE_HOME/.bash_profile" ]]; then
  sed -i '/# >>> osx-reims-os >>>/,/# <<< osx-reims-os <<</d' "$APPLIANCE_HOME/.bash_profile"
fi

loginctl enable-linger "$APPLIANCE_USER" >/dev/null 2>&1 || true

# Servico systemd nativo da sessao grafica no tty1 (substitui getty@tty1)
log "Registrando osx-reims-os-session.service em graphical.target"
sed \
  -e "s|__APPLIANCE_USER__|${APPLIANCE_USER}|g" \
  -e "s|__APPLIANCE_HOME__|${APPLIANCE_HOME}|g" \
  "$PROJECT_DIR/config/systemd/osx-reims-os-session.service" \
  > /etc/systemd/system/osx-reims-os-session.service

# Remove override antigo de agetty se existir
rm -f /etc/systemd/system/getty@tty1.service.d/autologin.conf 2>/dev/null || true

if [[ $LOCK_TTY -eq 1 ]]; then
  info "Bloqueando tty2 (--lock-tty)"
  systemctl mask getty@tty2.service >/dev/null 2>&1 || true
fi

# --- 11. Regra sudoers minima para osx-reims-net (bridge sem senha) -----------
if [[ $PASSWORDLESS_NET -eq 1 ]]; then
  log "Configurando permissao sudo restrita para osx-reims-net"
  cat > /etc/sudoers.d/osx-reims-os-net <<EOF
# Permite ao operador gerenciar apenas a bridge osxbr0 do OSX-REIMS
${APPLIANCE_USER} ALL=(root) NOPASSWD: /usr/lib/osx-reims/osx-reims-net
EOF
  chmod 0440 /etc/sudoers.d/osx-reims-os-net
  visudo -cf /etc/sudoers.d/osx-reims-os-net >/dev/null || {
    rm -f /etc/sudoers.d/osx-reims-os-net
    die "Falha na validacao do sudoers."
  }
fi

# --- 12. Habilita servicos nativos e define graphical.target ------------------
systemctl daemon-reload
systemctl enable udisks2.service >/dev/null 2>&1 || true
systemctl disable getty@tty1.service >/dev/null 2>&1 || true
systemctl enable osx-reims-os-session.service >/dev/null 2>&1 || true
systemctl enable reims-vm-shutdown.service >/dev/null 2>&1 || true
systemctl set-default graphical.target >/dev/null 2>&1 || true
if command -v udevadm >/dev/null 2>&1; then
  udevadm control --reload-rules >/dev/null 2>&1 || true
  udevadm trigger --subsystem-match=usb --subsystem-match=block >/dev/null 2>&1 || true
fi

cat <<EOF

====================================================================
 OSX-REIMS OS integrado ao sistema com sucesso!
====================================================================

  Ao reiniciar, o boot ira direto do splash Plymouth para o
  OSX-REIMS (ou direto para a VM macOS #${AUTOSTART_VM_ID:-configurada}).

  Comandos uteis:
    sudo reims-os-ctl autostart-vm <ID>     # Liga direto na VM macOS
    sudo reims-os-ctl poweroff-on-exit on   # Desliga PC ao desligar VM
    sudo reims-os-ctl display x11|wayland   # Troca servidor grafico
    reims-os-ctl status                     # Diagnostico completo
    Ctrl+Alt+F2                             # Console administrativo

  Proximo passo:
    sudo reboot

EOF
