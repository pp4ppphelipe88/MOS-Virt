#!/usr/bin/env bash
#
# firstboot.sh
#
# Executado uma unica vez pelo reims-firstboot.service apos a instalacao pela ISO.
# Se houver /opt/osx-reims-os/wifi.conf, conecta no Wi-Fi via netplan antes de
# rodar o setup-appliance.sh (que instala NetworkManager/nmtui e o resto do SO).
set -uo pipefail

LOG="/var/log/osx-reims-os-firstboot.log"
exec > >(tee -a "$LOG") 2>&1

CONF="/opt/osx-reims-os/install.conf"
WIFI_CONF="/opt/osx-reims-os/wifi.conf"
INSTALL_USER="reims"
SETUP_FLAGS="--display x11 --gpu auto"
[[ -r "$CONF" ]] && . "$CONF" || true

echo "========================================================================"
echo "  MOS-Virt / OSX-REIMS OS - Configuracao inicial do sistema"
echo "========================================================================"
echo

has_internet() {
  curl -fsS --max-time 5 https://archive.ubuntu.com/ubuntu/ >/dev/null 2>&1 \
    || getent hosts archive.ubuntu.com >/dev/null 2>&1
}

find_wifi_iface() {
  local d
  for d in /sys/class/net/*; do
    if [[ -d "${d}/wireless" || -e "${d}/phy80211" ]]; then
      basename "$d"
      return 0
    fi
  done
  return 1
}

apply_wifi_netplan() {
  local iface="$1" ssid="$2" pw="${3:-}"
  export WF_IFACE="$iface" WF_SSID="$ssid" WF_PASS="$pw"
  python3 - <<'PY'
import json, os
iface = os.environ["WF_IFACE"]
ssid = os.environ["WF_SSID"]
pw = os.environ.get("WF_PASS", "")
lines = [
    "network:",
    "  version: 2",
    "  wifis:",
    f"    {iface}:",
    "      dhcp4: true",
    "      access-points:",
    f"        {json.dumps(ssid)}:",
]
if pw:
    lines.append(f"          password: {json.dumps(pw)}")
else:
    lines.append("          {}")
os.makedirs("/etc/netplan", exist_ok=True)
out = "/etc/netplan/60-mos-virt-wifi.yaml"
with open(out, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")
os.chmod(out, 0o600)
PY
  netplan apply >/dev/null 2>&1 || true
  sleep 8
}

apply_preconfigured_wifi() {
  [[ -r "$WIFI_CONF" ]] || return 0
  # shellcheck disable=SC1090
  . "$WIFI_CONF"
  [[ -n "${WIFI_SSID:-}" ]] || return 0

  command -v rfkill >/dev/null 2>&1 && rfkill unblock wifi >/dev/null 2>&1 || true

  local iface
  iface="$(find_wifi_iface || true)"
  if [[ -z "$iface" ]]; then
    echo "AVISO: Nenhum adaptador Wi-Fi encontrado para conectar em '${WIFI_SSID}'."
    return 0
  fi

  echo "Conectando ao Wi-Fi '${WIFI_SSID}' na interface ${iface}..."
  if command -v netplan >/dev/null 2>&1; then
    apply_wifi_netplan "$iface" "$WIFI_SSID" "${WIFI_PASSWORD:-}"
  fi
}

interactive_wifi_setup() {
  local iface ssid pw
  iface="$(find_wifi_iface || true)"
  [[ -n "$iface" ]] || return 1
  command -v netplan >/dev/null 2>&1 || return 1
  [[ -t 0 ]] || return 1

  command -v rfkill >/dev/null 2>&1 && rfkill unblock wifi >/dev/null 2>&1 || true
  ip link set "$iface" up >/dev/null 2>&1 || true

  echo
  echo "Adaptador Wi-Fi detectado: ${iface}"
  if command -v iw >/dev/null 2>&1; then
    echo "Redes Wi-Fi proximas:"
    iw dev "$iface" scan 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | awk 'NF && !seen[$0]++' | head -n 20 || true
    echo
  fi
  echo "Digite o nome da rede Wi-Fi (SSID) ou pressione Enter para pular:"
  read -r ssid
  [[ -n "$ssid" ]] || return 1
  echo "Digite a senha do Wi-Fi '${ssid}' (ou Enter se rede aberta):"
  read -r -s pw
  echo
  echo "Conectando em '${ssid}'..."
  apply_wifi_netplan "$iface" "$ssid" "$pw"
  # Salva temporariamente para o setup-appliance.sh migrar ao NetworkManager
  {
    printf 'WIFI_SSID=%q\n' "$ssid"
    printf 'WIFI_PASSWORD=%q\n' "$pw"
  } > "$WIFI_CONF"
  chmod 0600 "$WIFI_CONF"
}

if ! has_internet; then
  apply_preconfigured_wifi
fi

if ! has_internet; then
  echo "Sem conexao com a internet ainda."
  if interactive_wifi_setup && has_internet; then
    echo "Wi-Fi conectado com sucesso!"
  fi
fi

if ! has_internet; then
  echo "Aguardando conexao com a internet para concluir a instalacao dos pacotes..."
  echo "(Conecte um cabo Ethernet, ou pressione Ctrl+Alt+F2 para configurar Wi-Fi.)"
  for ((i = 1; i <= 30; i++)); do
    if has_internet; then
      echo "Conexao detectada!"
      break
    fi
    sleep 5
  done
fi

if ! has_internet; then
  echo
  echo "AVISO: Sem conexao com a internet no momento."
  echo "Quando estiver conectado, execute manualmente:"
  echo "  sudo /opt/osx-reims-os/scripts/setup-appliance.sh --user ${INSTALL_USER} ${SETUP_FLAGS}"
  echo "Log salvo em: ${LOG}"
  exit 1
fi

DEB="$(find /opt/osx-reims-os/deb -maxdepth 1 -name 'osx-reims_*_amd64.deb' -print -quit 2>/dev/null || true)"
# shellcheck disable=SC2206
ARGS=(--user "$INSTALL_USER" --yes $SETUP_FLAGS)
if [[ -n "$DEB" ]]; then
  ARGS+=(--deb "$DEB")
fi

chmod +x /opt/osx-reims-os/scripts/* 2>/dev/null || true
if /opt/osx-reims-os/scripts/setup-appliance.sh "${ARGS[@]}"; then
  rm -f /opt/osx-reims-os/setup-pending
  systemctl disable reims-firstboot.service >/dev/null 2>&1 || true
  echo
  echo "=== Configuracao concluida! Reiniciando em 5 segundos... ==="
  sleep 5
  systemctl reboot
else
  rc=$?
  echo
  echo "ERRO: setup-appliance.sh falhou (codigo ${rc})."
  echo "Verifique o log em ${LOG} e tente novamente com:"
  echo "  sudo /opt/osx-reims-os/scripts/setup-appliance.sh ${ARGS[*]}"
  exit "$rc"
fi
