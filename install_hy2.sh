#!/usr/bin/env bash
#
# install_hy2.sh — Instalador Automatizado de Hysteria v2 (apernet/hysteria)
# Optimizado para HTTP Conexión / CRISDEV VPN
#
# Características v2 exclusivas:
# - Salamander Obfuscation (Blake3 KDF) anti-DPI
# - Congestion Control BBR nativo
# - Dynamic Port Hopping (20000-50000 -> 443)
# - Masquerade Reverse Proxy (anti-sondeo de operadoras)
# - QUIC Connection Migration (RFC 9000) & Safe MTU Clamping
#
# (c) 2026 CRISDEV
#

set -e

# Configuración por defecto
DEFAULT_PORT="443"
DEFAULT_HOP_RANGE="20000:50000"
DEFAULT_AUTH="crisdev"
DEFAULT_OBFS="crisdev"
DEFAULT_UP="100 mbps"
DEFAULT_DOWN="1000 mbps"
DEFAULT_MASQUERADE="https://news.ycombinator.com"

CONFIG_DIR="/etc/hysteria"
CONFIG_FILE="$CONFIG_DIR/server.yaml"
BIN_PATH="/usr/local/bin/hysteria"
SERVICE_FILE="/etc/systemd/system/hysteria-server.service"

# Colores para salida de terminal
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

echo -e "${CYAN}${BOLD}"
echo "=========================================================="
echo "    INSTALADOR HYSTERIA v2 — HTTP CONEXIÓN / CRISDEV      "
echo "=========================================================="
echo -e "${NC}"

# Verificar root
if [[ $EUID -ne 0 ]]; then
   echo -e "${RED}Error: Este script debe ejecutarse como root (sudo).${NC}"
   exit 1
fi

# Detectar arquitectura
ARCH=$(uname -m)
case $ARCH in
    x86_64)  HY_ARCH="amd64" ;;
    aarch64) HY_ARCH="arm64" ;;
    armv7l)  HY_ARCH="arm" ;;
    i386|i686) HY_ARCH="386" ;;
    *) echo -e "${RED}Arquitectura no soportada: $ARCH${NC}"; exit 1 ;;
esac

echo -e "${YELLOW}Detectada arquitectura del servidor: ${GREEN}$ARCH ($HY_ARCH)${NC}"

# Instalar dependencias
echo -e "${YELLOW}Instalando paquetes requeridos (curl, openssl, iptables)...${NC}"
if command -v apt-get &>/dev/null; then
    apt-get update -y && apt-get install -y curl openssl iptables iptables-persistent ca-certificates
elif command -v yum &>/dev/null; then
    yum install -y curl openssl iptables iptables-services ca-certificates
elif command -v dnf &>/dev/null; then
    dnf install -y curl openssl iptables iptables-services ca-certificates
fi

# Optimizar Kernel Linux para QUIC y BBR
echo -e "${YELLOW}Optimizando parámetros de kernel (sysctl) para UDP de alto rendimiento...${NC}"
cat << 'EOF' > /etc/sysctl.d/99-hysteria.conf
# Buffers UDP para evitar pérdidas de paquetes en QUIC 1Gbps
net.core.rmem_max=8388608
net.core.wmem_max=8388608
net.core.rmem_default=2097152
net.core.wmem_default=2097152
# Habilitar BBR en el stack del kernel
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
# Forwarding
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
sysctl --system &>/dev/null || true

# Obtener última versión de Hysteria v2
echo -e "${YELLOW}Descargando último binario oficial de Hysteria v2...${NC}"
LATEST_TAG=$(curl -fsSL https://api.github.com/repos/apernet/hysteria/releases/latest | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
if [ -z "$LATEST_TAG" ]; then
    LATEST_TAG="app/v2.6.1"
fi
echo -e "${GREEN}Versión seleccionada: $LATEST_TAG${NC}"

DOWNLOAD_URL="https://github.com/apernet/hysteria/releases/download/${LATEST_TAG}/hysteria-linux-${HY_ARCH}"
curl -L -f --retry 3 -o "$BIN_PATH" "$DOWNLOAD_URL"
chmod 755 "$BIN_PATH"

mkdir -p "$CONFIG_DIR"

# Parámetros interactivos o por defecto
read -p "Puerto UDP principal [$DEFAULT_PORT]: " INPUT_PORT
PORT=${INPUT_PORT:-$DEFAULT_PORT}

read -p "Rango de puertos Port Hopping [$DEFAULT_HOP_RANGE]: " INPUT_HOP
HOP_RANGE=${INPUT_HOP:-$DEFAULT_HOP_RANGE}

read -p "Contraseña de autenticación (auth) [$DEFAULT_AUTH]: " INPUT_AUTH
AUTH=${INPUT_AUTH:-$DEFAULT_AUTH}

read -p "Contraseña de obfuscación Salamander (obfs) [$DEFAULT_OBFS]: " INPUT_OBFS
OBFS=${INPUT_OBFS:-$DEFAULT_OBFS}

read -p "URL para Masquerade (DPI evasión) [$DEFAULT_MASQUERADE]: " INPUT_MASQ
MASQ_URL=${INPUT_MASQ:-$DEFAULT_MASQUERADE}

# Generar Certificado TLS Autofirmado con SAN
CERT_FILE="$CONFIG_DIR/server.crt"
KEY_FILE="$CONFIG_DIR/server.key"

PUBLIC_IP=$(curl -s4 https://api.ip.sb/ip || curl -s4 https://ifconfig.me || echo "127.0.0.1")

echo -e "${YELLOW}Generando certificado TLS autofirmado de 10 años para IP: $PUBLIC_IP...${NC}"
openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
  -keyout "$KEY_FILE" \
  -out "$CERT_FILE" \
  -subj "/CN=$PUBLIC_IP" \
  -addext "subjectAltName=IP:$PUBLIC_IP" &>/dev/null

chmod 600 "$KEY_FILE"
chmod 644 "$CERT_FILE"

# Generar archivo de configuración YAML de Hysteria v2
echo -e "${YELLOW}Generando $CONFIG_FILE...${NC}"
cat << EOF > "$CONFIG_FILE"
# Configuración Servidor Hysteria v2 — Generado para HTTP Conexión
listen: :$PORT

tls:
  cert: $CERT_FILE
  key: $KEY_FILE

auth:
  type: password
  password: "$AUTH"

obfs:
  type: salamander
  salamander:
    password: "$OBFS"

quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 16777216
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 33554432
  maxIdleTimeout: 60s
  keepAlivePeriod: 10s

bandwidth:
  up: $DEFAULT_UP
  down: $DEFAULT_DOWN

masquerade:
  type: proxy
  proxy:
    url: $MASQ_URL
    rewriteHost: true

outbounds:
  - name: direct
    type: direct
    direct:
      mode: auto
EOF

# Configurar Reglas de Port Hopping en iptables
if [ -n "$HOP_RANGE" ]; then
    echo -e "${YELLOW}Configurando redirección Port Hopping ($HOP_RANGE -> $PORT)...${NC}"
    HOP_START=$(echo "$HOP_RANGE" | cut -d':' -f1 | cut -d'-' -f1)
    HOP_END=$(echo "$HOP_RANGE" | cut -d':' -f2 | cut -d'-' -f2)
    
    # Remover reglas duplicadas previas si existían
    iptables -t nat -D PREROUTING -p udp --dport "${HOP_START}:${HOP_END}" -j REDIRECT --to-ports "$PORT" 2>/dev/null || true
    iptables -t nat -A PREROUTING -p udp --dport "${HOP_START}:${HOP_END}" -j REDIRECT --to-ports "$PORT"
    
    # Guardar reglas persistentes
    if command -v netfilter-persistent &>/dev/null; then
        netfilter-persistent save &>/dev/null || true
    elif command -v service &>/dev/null && [ -f /etc/init.d/iptables-persistent ]; then
        service iptables-persistent save &>/dev/null || true
    fi
fi

# Configurar Servicio Systemd
echo -e "${YELLOW}Creando servicio systemd en $SERVICE_FILE...${NC}"
cat << EOF > "$SERVICE_FILE"
[Unit]
Description=Hysteria v2 Server (HTTP Conexión)
After=network.target network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=root
WorkingDirectory=$CONFIG_DIR
ExecStart=$BIN_PATH server -c $CONFIG_FILE
Restart=always
RestartSec=3
LimitNOFILE=1048576
LimitNPROC=512
OOMScoreAdjust=-100

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable hysteria-server
systemctl restart hysteria-server

sleep 1
if systemctl is-active --quiet hysteria-server; then
    echo -e "${GREEN}${BOLD}¡Servicio Hysteria v2 iniciado con ÉXITO!${NC}"
else
    echo -e "${RED}El servicio no pudo iniciar. Revisa con: journalctl -u hysteria-server -e${NC}"
fi

# Resumen de Configuración para el Usuario
echo -e "\n${CYAN}==========================================================${NC}"
echo -e "${GREEN}${BOLD}      DATOS PARA CONFIGURAR EN HTTP CONEXIÓN / GEN        ${NC}"
echo -e "${CYAN}==========================================================${NC}"
echo -e "Servidor (Host):        ${YELLOW}$PUBLIC_IP${NC}"
echo -e "Puerto Directo:         ${YELLOW}$PORT${NC}"
echo -e "Rango Port Hopping:     ${YELLOW}${HOP_RANGE//:/-}${NC}"
echo -e "Contraseña (Auth):      ${YELLOW}$AUTH${NC}"
echo -e "Salamander Obfs:        ${YELLOW}$OBFS${NC}"
echo -e "SNI / Masquerade:       ${YELLOW}$PUBLIC_IP${NC} (o tu Bug Host en caso de zero-rating)"
echo -e "Versión Hysteria:       ${YELLOW}v2${NC}"
echo -e "${CYAN}==========================================================${NC}"
echo -e "Comandos útiles en el VPS:"
echo -e "  Ver estado:   ${BOLD}systemctl status hysteria-server${NC}"
echo -e "  Ver logs:     ${BOLD}journalctl -u hysteria-server -f${NC}"
echo -e "  Reiniciar:    ${BOLD}systemctl restart hysteria-server${NC}"
echo -e "${CYAN}==========================================================\n${NC}"
