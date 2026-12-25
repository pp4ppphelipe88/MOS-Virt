#!/usr/bin/env bash
#
# firstboot.sh
#
# Executado uma unica vez pelo reims-firstboot.service apos a instalacao pela ISO.
# Aguarda rede (se necessario), roda o setup-appliance.sh e reinicia direto no
# MOS-Virt / OSX-REIMS OS.
set -uo pipefail

LOG="/var/log/osx-reims-os-firstboot.log"
exec > >(tee -a "$LOG") 2>&1

CONF="/opt/osx-reims-os/install.conf"
INSTALL_USER="reims"
SETUP_FLAGS="--display x11 --gpu auto"
[[ -r "$CONF" ]] && . "$CONF" || true

echo "========================================================================"
echo "  MOS-Virt / OSX-REIMS OS - Configuracao inicial do sistema"
echo "========================================================================"
echo

# Aguarda conexao com a internet (o setup precisa baixar pacotes base/drivers)
has_internet() {
  curl -fsS --max-time 5 https://archive.ubuntu.com/ubuntu/ >/dev/null 2>&1 \
    || getent hosts archive.ubuntu.com >/dev/null 2>&1
}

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
