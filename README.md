# OSX-REIMS OS (Appliance Linux Integrado)

Integra o **OSX-REIMS** diretamente ao **Ubuntu Server 26.04 LTS (`amd64`)** para que o sistema inteiro funcione como um único appliance dedicado ao **OSX-REIMS / macOS com Reims vGPU** — sem desktop Linux, sem prompt de login e sem menu intermediário.

> **Aviso de licença:** Este projeto **não inclui, não modifica e não redistribui** o OSX-REIMS. Você fornece sua própria cópia oficial (`osx-reims_<versao>_amd64.deb`). Se embutir o `.deb` na ISO gerada pelo `build-iso.sh`, trate-a como **estritamente de uso pessoal**, conforme a EULA do OSX-REIMS.

---

## O que é integrado ao sistema operacional

- **Boot silencioso e visual próprio:**
  - **GRUB oculto** (`GRUB_TIMEOUT=0`, `GRUB_DISTRIBUTOR="OSX-REIMS OS"`, `quiet splash`).
  - **Tema Plymouth nativo** (`osx-reims-os`): fundo preto absoluto, título centralizado e barra de progresso fina (mantendo `ID=ubuntu` e `VERSION_ID=26.04` intactos em `/etc/os-release` para total compatibilidade com `apt`, `ubuntu-drivers` e `osx-reims doctor`).
- **Sessão gráfica como serviço nativo do `systemd` (`osx-reims-os-session.service`):**
  - Substitui o `getty@tty1.service` diretamente em `graphical.target` (sem flash de `login:` nem gambiarra em `.bash_profile`).
  - **X11 + Openbox (padrão, recomendado):** sem barras/menus extras e sem o popup *"allow inhibiting shortcuts"* do Wayland/GNOME.
  - **Wayland + Cage + Foot (opcional):** `--display wayland` ou `sudo reims-os-ctl display wayland`.
- **Fluxo direto, sem menu wrapper:**
  1. Se o `.deb` ainda não estiver instalado → detecta automaticamente um `osx-reims_*_amd64.deb` em pendrive (ou aguarda envio via SSH).
  2. Se o Reims vGPU ainda não foi compilado → abre **direto o `osx-reims setup`** (aceite da EULA e build).
  3. Se `--autostart-vm <ID>` estiver ativo → inicia **direto a VM macOS** em tela cheia (e com `--poweroff-on-vm-exit`, desligar o macOS **desliga o PC inteiro**).
  4. Caso contrário → abre **direto o console oficial `osx-reims`** em tela cheia.
- **Desligamento ACPI limpo das VMs (`reims-vm-shutdown.service`):**
  - Ao desligar/reiniciar o PC (inclusive pelo botão Power configurado no `systemd-logind`), o sistema envia `system_powerdown` via socket QMP para as VMs macOS ativas e aguarda até 45 s antes de encerrar o host — protegendo o disco persistente `macos.img`.
- **Polkit + áudio PipeWire + rede `systemd-networkd`:**
  - Operador pode reiniciar/desligar o host sem senha de root (via Polkit).
  - `pipewire`, `pipewire-pulse` e `wireplumber` sobem automaticamente na sessão.
  - `sudoers` restrito apenas para `/usr/lib/osx-reims/osx-reims-net` (suporte nativo a `systemd-networkd` para bridge).
- **Detecção automática e passthrough USB para dentro da VM macOS (`udev` + `udisks2` + `libusb` + QMP):**
  - Instala **`libusb-1.0-0-dev`** antes do `osx-reims setup`, permitindo que o QEMU do Reims vGPU seja compilado com **`usb-host`**.
  - **Com a VM macOS ligada:** qualquer pendrive, HD externo, cartão SD ou periférico USB novo conectado é **entregue automaticamente para dentro do macOS** via QMP (`xhci.0`) — **sem** montar no Linux ao mesmo tempo (evita corromper arquivos) e **ignorando** hubs, a placa de rede da internet do host e teclados/mouses (para você não perder controle). Ao remover o cabo, é desconectado da VM automaticamente.
  - **Com a VM desligada (ex.: primeiro boot):** pendrives/HDs externos (FAT32, exFAT, NTFS, ext4, HFS+) são montados automaticamente no Linux host em `/media/<usuario>/<nome>`.
  - Exceções por `VID:PID` podem ser adicionadas em `/etc/osx-reims-os/usb-ignore.list`.
  - *(Se você já tinha compilado o Reims vGPU antes desta atualização, rode `osx-reims rebuild-reims` para ativar o `usb-host` no QEMU.)*
- **Wi-Fi integrado (`NetworkManager` + `nmtui`):**
  - Pressione **`W`** nas telas do sistema ou execute `reims-os-ctl wifi` para escolher a rede Wi-Fi e digitar a senha (sem precisar de cabo).
  - Opcionalmente, na hora de gerar a ISO no GitHub Actions, preencha `wifi_ssid` e crie o secret **`WIFI_PASSWORD`** para o sistema já conectar no Wi-Fi automaticamente no primeiro boot!
  - *(Na VM macOS, a internet do Wi-Fi funciona normalmente via NAT padrão; apenas o modo Bridge exige cabo.)*
- **Console de manutenção fora da UI:** `Ctrl+Alt+F2` (`tty2`) ou SSH (pode ser desativado com `--lock-tty`).

---

## Estrutura do projeto

```text
osx-reims-os/
├── README.md
├── scripts/
│   ├── setup-appliance.sh     # Integra o OSX-REIMS ao Ubuntu Server 26.04
│   ├── build-iso.sh           # Gera ISO bootável autoinstall
│   ├── reims-display-launch   # Launcher da sessão gráfica (chamado pelo systemd)
│   ├── reims-kiosk-session    # Fluxo direto (deb -> setup -> VM ou osx-reims)
│   ├── reims-vm-shutdown      # Desligamento ACPI gracioso via QMP
│   └── reims-os-ctl           # CLI de administração e diagnóstico
├── config/
│   ├── plymouth/              # Tema de boot OSX-REIMS OS
│   ├── grub/99-osx-reims-os.cfg
│   ├── polkit/50-osx-reims-os.rules
│   ├── openbox/               # rc.xml e autostart minimalistas
│   ├── x11/10-monitor-nodpms.conf
│   ├── systemd/
│   │   ├── osx-reims-os-session.service
│   │   ├── reims-vm-shutdown.service
│   │   ├── logind-appliance.conf
│   │   ├── reims-firstboot.service
│   │   └── getty-autologin.conf (legado/referência)
│   └── modprobe.d/reims-os-kvm-nested.conf
└── autoinstall/
    ├── user-data.template     # Subiquity autoinstall (Ubuntu Server 26.04)
    └── meta-data
```

---

## Requisitos

- CPU `x86_64` com **Intel VT-x / AMD-V** ativado na BIOS/UEFI.
- GPU com **Vulkan** (Intel, AMD ou NVIDIA).
  - Para **NVIDIA**, **desative o Secure Boot** antes da instalação automática do driver proprietário (evita travar no cadastro de chave MOK).
- Mínimo **14 GB livres** só para Reims vGPU + Rust (mais o espaço das VMs macOS).
- Conexão com a internet para instalar pacotes base e compilar o Reims vGPU.

---

## Instalação rápida (sobre Ubuntu Server 26.04 LTS)

```bash
chmod +x osx-reims-os/scripts/*
sudo ./osx-reims-os/scripts/setup-appliance.sh \
  --user reims \
  --deb ./osx-reims_0.6.0_amd64.deb
sudo passwd reims   # se o usuário foi criado agora
sudo reboot
```

Para **ligar o PC direto na sua VM macOS** e **desligar o PC quando o macOS desligar**, depois de criar a VM (ex.: VM `#1`):

```bash
sudo reims-os-ctl autostart-vm 1
sudo reims-os-ctl poweroff-on-exit on
```

*(Ou passe `--autostart-vm 1 --poweroff-on-vm-exit` já no `setup-appliance.sh` ou `build-iso.sh`.)*

---

## Gerar a ISO automaticamente pelo GitHub Actions

Este repositório já inclui o workflow [`.github/workflows/build-iso.yml`](.github/workflows/build-iso.yml) para construir a ISO limpa (sem `.deb` embutido, em respeito à EULA do OSX-REIMS).

1. *(Recomendado)* Em **Settings → Secrets and variables → Actions → New repository secret**, crie o secret `APPLIANCE_PASSWORD` com a senha desejada para o usuário operador (se omitir, o workflow usa `reims` como senha inicial — troque após instalar).
2. Abra a aba **Actions → MOS-Virt - Validate & Build ISO → Run workflow**.
3. Escolha as opções desejadas (`display_mode`, `gpu_mode`, `autostart_vm_id`, `poweroff_on_vm_exit`, etc.) e clique em **Run workflow**.
4. Ao finalizar, abra a aba **Releases** do repositório e baixe a ISO (muito mais rápido que Artifacts).
   - Se a ISO ficar acima do limite de 2 GiB do GitHub Releases, ela é dividida automaticamente em partes de 1900 MiB junto com **`juntar-iso.bat`** (Windows) e **`juntar-iso.sh`** (Linux/macOS) — baixe tudo na mesma pasta e dê dois cliques em `juntar-iso.bat`.
5. Grave a ISO em um pendrive usando **modo DD** no Rufus (ou `dd` / BalenaEtcher — evita erros do instalador na hora de ler o `/cdrom`). No primeiro boot após instalar, basta colocar seu `osx-reims_*_amd64.deb` oficial em um pendrive (ou enviar via SSH) que o sistema detecta e instala.

> **Dicas se o instalador já crashou antes:**
> - Escolha **`MOS-Virt / OSX-REIMS OS (Instalacao Automatica)`** no menu de boot (ou **`Automatica - Safe Graphics`** se a GPU der tela preta/crash).
> - A instalação é **100% offline-safe** (não tenta atualizar o instalador nem baixar pacotes durante o Subiquity; os pacotes são instalados no primeiro boot).
> - Se o disco alvo já teve partições antigas (LVM/RAID/macOS), limpe a tabela antes com `sudo wipefs -a /dev/sdX` (no shell do instalador).

---

## Gerar ISO bootável (localmente, em Linux ou WSL2)

```bash
sudo apt install xorriso p7zip-full openssl python3
chmod +x osx-reims-os/scripts/*

./osx-reims-os/scripts/build-iso.sh \
  --ubuntu-iso ubuntu-26.04-live-server-amd64.iso \
  --output osx-reims-os-26.04-amd64.iso \
  --user reims \
  --display x11 \
  --gpu auto \
  --deb ./osx-reims_0.6.0_amd64.deb
```

O instalador pergunta **apenas qual disco formatar** (`interactive-sections: [storage]`). No primeiro boot após a instalação, o `reims-firstboot.service` conclui toda a integração automaticamente (log em `/var/log/osx-reims-os-firstboot.log`) e reinicia direto no **OSX-REIMS OS**.

---

## Comandos do `reims-os-ctl`

| Comando | Função |
| --- | --- |
| `reims-os-ctl status` | Mostra base, kernel, serviços integrados, Plymouth, KVM, Vulkan, rede, bridge e OSX-REIMS. |
| `reims-os-ctl usb [list\|status\|auto\|hid\|mount\|eject\|attach\|detach]` | Lista USBs, checa `usb-host` no QEMU, liga/desliga passthrough automático para a VM e monta/ejeta no host. |
| `sudo reims-os-ctl autostart-vm <ID>\|off` | Define qual VM macOS abre direto ao ligar o PC (ou volta ao console `osx-reims`). |
| `sudo reims-os-ctl poweroff-on-exit on\|off` | Liga/desliga o desligamento automático do PC quando a VM autostart encerra. |
| `sudo reims-os-ctl display x11\|wayland` | Alterna o servidor gráfico do próximo boot. |
| `reims-os-ctl network-menu` | Exibe interfaces e status da bridge `osxbr0`. |
| `reims-os-ctl wifi [tui\|list\|connect]` | Abre seletor visual de Wi-Fi (`nmtui`), lista redes ou conecta via `nmcli`. |
| `sudo reims-os-ctl install-deb <arq.deb>` | Instala ou atualiza seu pacote `.deb` oficial. |
| `reims-os-ctl graceful-shutdown` | Testa/dispara ACPI `system_powerdown` via QMP nas VMs ativas. |
| `reims-os-ctl reboot` / `poweroff` | Reinicia ou desliga o host (com shutdown limpo da VM). |

---

## Atalhos

- **`Alt+Tab`**: alterna entre a janela da VM macOS e o console do OSX-REIMS.
- **`Ctrl+Alt+Super`**: devolve teclado/mouse da VM para o Linux (padrão do Reims vGPU).
- **`Ctrl+Alt+F2`**: console administrativo (`tty2`), caso `--lock-tty` não tenha sido usado.
