#!/bin/bash
set -e

# ==============================================================================
# Unified Zabbix 7.0 LTS + Wazuh 4.14 Server & Web Control Panel
# ==============================================================================

if [ "$EUID" -ne 0 ]; then
  echo "[ERROR] กรุณารันสคริปต์ด้วยสิทธิ์ root (sudo -i)"
  exit 1
fi

DB_PASS="${DB_PASS:-}"
WEB_PORT="${WEB_PORT:-8080}"
PANEL_PORT="${PANEL_PORT:-5000}"
PANEL_USER="${PANEL_USER:-admin}"
PANEL_PASS="${PANEL_PASS:-zabbix}"
WAZUH_VER="${WAZUH_VER:-4.14}"
WAZUH_PASS="${WAZUH_PASS:-}"
SERVER_IP=$(hostname -I | awk '{print $1}')

# เมนูเลือกรูปแบบการติดตั้ง (รองรับทั้ง curl | bash และ bash server.sh)
INSTALL_MODE="${INSTALL_MODE:-}"
if [ -z "$INSTALL_MODE" ]; then
  if [ -r /dev/tty ]; then
    echo "============================================================"
    echo "  เลือกรูปแบบการติดตั้งบนเครื่อง Server ($SERVER_IP)"
    echo "  1) ลงเฉพาะ Zabbix 7.0 LTS + Web Control Panel"
    echo "  2) ลงเฉพาะ Wazuh 4.14 All-in-one + Web Control Panel"
    echo "  3) ลงรวมทั้งคู่ (Zabbix 7.0 + Wazuh 4.14) + Web Control Panel"
    echo "============================================================"
    read -rp "กรุณาเลือกหมายเลข [1-3] (ค่าเริ่มต้น 1): " CHOICE < /dev/tty
    case "$CHOICE" in
      2) INSTALL_MODE="wazuh" ;;
      3) INSTALL_MODE="both" ;;
      *) INSTALL_MODE="zabbix" ;;
    esac
  else
    INSTALL_MODE="zabbix"
  fi
fi

INSTALL_ZABBIX="n"
INSTALL_WAZUH="n"
case "$INSTALL_MODE" in
  zabbix) INSTALL_ZABBIX="y" ;;
  wazuh)  INSTALL_WAZUH="y" ;;
  both)   INSTALL_ZABBIX="y"; INSTALL_WAZUH="y" ;;
  *)      echo "[ERROR] INSTALL_MODE ไม่ถูกต้อง (ใช้ได้เฉพาะ zabbix, wazuh, both)"; exit 1 ;;
esac

if [ "$INSTALL_ZABBIX" = "y" ] && [ -z "$DB_PASS" ]; then
  if [ -r /dev/tty ]; then
    while true; do
      read -rsp "กำหนดรหัสผ่านฐานข้อมูล Zabbix (PostgreSQL) [กด Enter เพื่อสุ่มอัตโนมัติ]: " DB_PASS_INPUT < /dev/tty
      echo "" > /dev/tty
      if [ -z "$DB_PASS_INPUT" ]; then
        DB_PASS=$(tr -dc 'A-Za-z0-9@#%_' </dev/urandom | head -c 16 || true)
        echo ">>> สุ่มรหัสผ่านฐานข้อมูล Zabbix ให้อัตโนมัติเรียบร้อย"
        break
      fi
      read -rsp "ยืนยันรหัสผ่านฐานข้อมูล Zabbix อีกครั้ง: " DB_PASS_CONFIRM < /dev/tty
      echo "" > /dev/tty
      if [ "$DB_PASS_INPUT" = "$DB_PASS_CONFIRM" ]; then
        DB_PASS="$DB_PASS_INPUT"
        break
      else
        echo "[WARN] รหัสผ่านไม่ตรงกัน กรุณาลองใหม่อีกครั้ง"
      fi
    done
  else
    DB_PASS=$(tr -dc 'A-Za-z0-9@#%_' </dev/urandom | head -c 16 || true)
  fi
fi

if [ "$INSTALL_WAZUH" = "y" ] && [ -z "$WAZUH_PASS" ] && [ -r /dev/tty ]; then
  echo "------------------------------------------------------------"
  echo "  ตั้งรหัสผ่าน Wazuh Dashboard (User: admin)"
  echo "  เงื่อนไข: 12-64 ตัวอักษร, มีพิมพ์ใหญ่, พิมพ์เล็ก, ตัวเลข และสัญลักษณ์ .,_+:@%^=~-"
  echo "------------------------------------------------------------"
  while true; do
    read -rsp "กำหนดรหัสผ่าน Wazuh [กด Enter เพื่อใช้รหัสที่ Wazuh สุ่มให้]: " WAZUH_PASS_INPUT < /dev/tty
    echo "" > /dev/tty
    if [ -z "$WAZUH_PASS_INPUT" ]; then
      echo ">>> จะใช้รหัสผ่านที่ Wazuh สุ่มให้อัตโนมัติ"
      break
    fi
    if [ ${#WAZUH_PASS_INPUT} -lt 12 ] || [ ${#WAZUH_PASS_INPUT} -gt 64 ] || \
       ! [[ "$WAZUH_PASS_INPUT" =~ [A-Z] ]] || ! [[ "$WAZUH_PASS_INPUT" =~ [a-z] ]] || \
       ! [[ "$WAZUH_PASS_INPUT" =~ [0-9] ]] || ! [[ "$WAZUH_PASS_INPUT" =~ [.,_+:@%^=~-] ]] || \
       ! [[ "$WAZUH_PASS_INPUT" =~ ^[A-Za-z0-9.,_+:@%^=~-]+$ ]]; then
      echo "[WARN] รหัสผ่านไม่ตรงตามเงื่อนไขของ Wazuh กรุณาลองใหม่อีกครั้ง"
      continue
    fi
    read -rsp "ยืนยันรหัสผ่าน Wazuh อีกครั้ง: " WAZUH_PASS_CONFIRM < /dev/tty
    echo "" > /dev/tty
    if [ "$WAZUH_PASS_INPUT" = "$WAZUH_PASS_CONFIRM" ]; then
      WAZUH_PASS="$WAZUH_PASS_INPUT"
      break
    else
      echo "[WARN] รหัสผ่านไม่ตรงกัน กรุณาลองใหม่อีกครั้ง"
    fi
  done
fi

echo "============================================================"
echo "  เริ่มติดตั้งระบบ (Server IP: $SERVER_IP | โหมด: $INSTALL_MODE)"
echo "============================================================"

# 1. ตั้งค่า SELinux เป็น permissive และลงเครื่องมือพื้นฐาน
setenforce 0 2>/dev/null || true
sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config
dnf install -y curl tar unzip wget -q

# 2. ติดตั้ง Zabbix 7.0 LTS (หากเลือกโหมด zabbix หรือ both)
if [ "$INSTALL_ZABBIX" = "y" ]; then
  echo "[STEP 1/5] ติดตั้งฐานข้อมูล PostgreSQL 15..."
  dnf install -y https://download.postgresql.org/pub/repos/yum/reporpms/EL-$(rpm -E %{rhel})-x86_64/pgdg-redhat-repo-latest.noarch.rpm 2>/dev/null || true
  dnf -qy module disable postgresql 2>/dev/null || true
  dnf install -y postgresql15-server postgresql15
  if [ ! -f /var/lib/pgsql/15/data/PG_VERSION ]; then
    /usr/pgsql-15/bin/postgresql-15-setup initdb
  fi
  systemctl enable --now postgresql-15

  DB_PASS_SQL="${DB_PASS//\'/\'\'}"
  su - postgres -c "psql -tc \"SELECT 1 FROM pg_roles WHERE rolname='zabbix'\" | grep -q 1 && psql -c \"ALTER USER zabbix WITH PASSWORD '$DB_PASS_SQL';\" || psql -c \"CREATE USER zabbix WITH PASSWORD '$DB_PASS_SQL';\""
  su - postgres -c "psql -tc \"SELECT 1 FROM pg_database WHERE datname='zabbix'\" | grep -q 1 || psql -c \"CREATE DATABASE zabbix OWNER zabbix;\""

  echo "[STEP 2/5] ติดตั้งแพ็กเกจ Zabbix 7.0 LTS และ PHP 8.2..."
  dnf module reset php -y 2>/dev/null || true
  dnf module enable php:8.2 -y 2>/dev/null || true
  rpm -Uvh --force https://repo.zabbix.com/zabbix/7.0/oracle/$(rpm -E %{rhel})/x86_64/zabbix-release-latest-7.0.el$(rpm -E %{rhel}).noarch.rpm
  dnf clean all
  dnf install -y zabbix-server-pgsql zabbix-web-pgsql zabbix-nginx-conf zabbix-sql-scripts zabbix-selinux-policy zabbix-agent2

  TABLE_COUNT=$(su - postgres -c "psql -d zabbix -tAc \"SELECT count(*) FROM information_schema.tables WHERE table_schema='public';\"")
  if [ "$TABLE_COUNT" -eq "0" ]; then
    echo ">>> นำเข้าโครงสร้างฐานข้อมูล Zabbix..."
    zcat /usr/share/zabbix-sql-scripts/postgresql/server.sql.gz | sudo -u zabbix psql zabbix
  fi

  sed -i 's/ident/md5/g; s/peer/trust/g' /var/lib/pgsql/15/data/pg_hba.conf
  systemctl restart postgresql-15
  sed -i '/^#\? *DBPassword=/d' /etc/zabbix/zabbix_server.conf
  printf 'DBPassword=%s\n' "$DB_PASS" >> /etc/zabbix/zabbix_server.conf

  DB_PASS_PHP="${DB_PASS//\\/\\\\}"
  DB_PASS_PHP="${DB_PASS_PHP//\'/\\\'}"
  mkdir -p /etc/zabbix/web
  cat <<EOF > /etc/zabbix/web/zabbix.conf.php
<?php
// Zabbix GUI configuration file.

\$DB['TYPE']     = 'POSTGRESQL';
\$DB['SERVER']   = 'localhost';
\$DB['PORT']     = '0';
\$DB['DATABASE'] = 'zabbix';
\$DB['USER']     = 'zabbix';
\$DB['PASSWORD'] = '$DB_PASS_PHP';

// Schema name. Used for PostgreSQL.
\$DB['SCHEMA'] = '';

// Used for TLS connection.
\$DB['ENCRYPTION']       = false;
\$DB['KEY_FILE']         = '';
\$DB['CERT_FILE']        = '';
\$DB['CA_FILE']          = '';
\$DB['VERIFY_HOST']      = false;
\$DB['CIPHER_LIST']      = '';

// Vault configuration. Supported only by HashiCorp Vault and CyberArk Vault.
\$DB['VAULT']            = '';
\$DB['VAULT_URL']        = '';
\$DB['VAULT_DB_PATH']    = '';
\$DB['VAULT_TOKEN']      = '';
\$DB['VAULT_CERT_FILE']  = '';
\$DB['VAULT_KEY_FILE']   = '';
\$DB['DOUBLE_IEEE754']   = true;

\$ZBX_SERVER      = 'localhost';
\$ZBX_SERVER_PORT = '10051';
\$ZBX_SERVER_NAME = 'Zabbix Server';

\$IMAGE_FORMAT_DEFAULT = IMAGE_FORMAT_PNG;
EOF
  PHP_USER=$(awk -F= '/^[[:space:]]*user[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/php-fpm.d/zabbix.conf 2>/dev/null || true)
  PHP_USER="${PHP_USER:-apache}"
  if chown "$PHP_USER:$PHP_USER" /etc/zabbix/web/zabbix.conf.php 2>/dev/null; then
    chmod 640 /etc/zabbix/web/zabbix.conf.php
  else
    chmod 644 /etc/zabbix/web/zabbix.conf.php
  fi

  cat <<EOF > /etc/nginx/conf.d/zabbix.conf
server {
    listen          $WEB_PORT;
    server_name     _;
    root            /usr/share/zabbix;
    index           index.php;

    location = /favicon.ico { access_log off; log_not_found off; }
    location / { try_files \$uri \$uri/ =404; }
    location /assets { access_log off; expires 10d; }
    location ~ /\.ht { deny all; }
    location ~ /(api\/|conf[^\.]|include|locale) { deny all; return 404; }
    location ~ [^/]\.php(/|\$) {
        fastcgi_pass    unix:/run/php-fpm/zabbix.sock;
        fastcgi_split_path_info ^(.+\.php)(/.+)\$;
        fastcgi_index   index.php;
        fastcgi_param   DOCUMENT_ROOT   /usr/share/zabbix;
        fastcgi_param   SCRIPT_FILENAME /usr/share/zabbix\$fastcgi_script_name;
        include         fastcgi_params;
        fastcgi_buffers 8 256k;
        fastcgi_buffer_size 128k;
    }
}
EOF

  sed -i 's|^;php_value\[date.timezone\].*|php_value[date.timezone] = Asia/Bangkok|' /etc/php-fpm.d/zabbix.conf

  systemctl enable --now zabbix-server zabbix-agent2 nginx php-fpm
  systemctl restart zabbix-server zabbix-agent2 nginx php-fpm
else
  echo "[STEP 1-2/5] ข้ามการติดตั้ง Zabbix Server (ตามตัวเลือกโหมด $INSTALL_MODE)"
fi

# 3. ติดตั้ง Wazuh Server (หากเลือกโหมด wazuh หรือ both)
if [ "$INSTALL_WAZUH" = "y" ]; then
  echo "[STEP 3/5] ติดตั้ง Wazuh $WAZUH_VER All-in-one (อาจใช้เวลา 10-20 นาที)..."
  cd /root
  curl -sO "https://packages.wazuh.com/${WAZUH_VER}/wazuh-install.sh"
  bash wazuh-install.sh -a -i
  chmod 600 /root/wazuh-install-files.tar 2>/dev/null || true
  if [ -n "$WAZUH_PASS" ]; then
    echo ">>> กำลังตั้งรหัสผ่าน Wazuh Dashboard (admin) ตามที่กำหนด..."
    WZ_PASS_TOOL="/usr/share/wazuh-indexer/tools/wazuh-passwords-tool.sh"
    if [ ! -f "$WZ_PASS_TOOL" ]; then
      curl -sO "https://packages.wazuh.com/${WAZUH_VER}/wazuh-passwords-tool.sh"
      WZ_PASS_TOOL="/root/wazuh-passwords-tool.sh"
    fi
    bash "$WZ_PASS_TOOL" -u admin -p "$WAZUH_PASS"
  fi
else
  echo "[STEP 3/5] ข้ามการติดตั้ง Wazuh Server (ตามตัวเลือกโหมด $INSTALL_MODE)"
fi

# 4. ติดตั้ง Web Control Panel (รองรับโหมด รวม / แยก Zabbix / แยก Wazuh)
echo "[STEP 4/5] ติดตั้ง Unified Web Control Panel (พอร์ต $PANEL_PORT)..."
dnf install -y python3 python3-pip
python3 -m pip install --upgrade pip -q
python3 -m pip install flask requests -q

mkdir -p /opt/zabbix-control
if [ "$INSTALL_WAZUH" = "y" ] && [ -n "$WAZUH_PASS" ]; then
  printf '%s' "$WAZUH_PASS" > /opt/zabbix-control/wazuh_admin_pass
  chmod 600 /opt/zabbix-control/wazuh_admin_pass
fi

cat <<'PYEOF' > /opt/zabbix-control/app.py
import json
import os
import re
import socket
import subprocess
from functools import wraps
from flask import Flask, request, jsonify, session, redirect, url_for, render_template_string, Response
import requests

app = Flask(__name__)
app.secret_key = os.environ.get("PANEL_SECRET", "zbx-wazuh-master-secret-2026")

PANEL_USER = os.environ.get("PANEL_USER", "admin")
PANEL_PASS = os.environ.get("PANEL_PASS", "zabbix")
CONFIG_FILE = "/opt/zabbix-control/config.json"

DEFAULT_CONFIG = {
    "url_linux_agent": "https://raw.githubusercontent.com/mumjean172004-jpg/zabbix-auto-deploy/main/linux-agent.sh",
    "url_win_agent": "https://raw.githubusercontent.com/mumjean172004-jpg/zabbix-auto-deploy/main/windows-agent.ps1",
    "zbx_server_ip": os.popen("hostname -I | awk '{print $1}'").read().strip() or "10.10.10.140",
    "zbx_web_port": "8080",
    "zbx_api_user": "Admin",
    "zbx_api_pass": "zabbix",
    "zbx_linux_prefix": "Linux Agent",
    "zbx_win_prefix": "Windows Agent",
    "wazuh_manager_ip": os.popen("hostname -I | awk '{print $1}'").read().strip() or "10.10.10.140",
    "wazuh_dash_port": "443",
    "wazuh_agent_ver": "4.14.11",
    "wazuh_linux_prefix": "Linux-Agent",
    "wazuh_win_prefix": "Windows-Agent",
}

def load_config():
    if os.path.exists(CONFIG_FILE):
        try:
            with open(CONFIG_FILE, "r", encoding="utf-8") as f:
                return {**DEFAULT_CONFIG, **json.load(f)}
        except Exception:
            pass
    return DEFAULT_CONFIG.copy()

def save_config(data):
    with open(CONFIG_FILE, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)

def check_service(name):
    port = 10051 if "zabbix" in name else 1514
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(1)
        if s.connect_ex(("127.0.0.1", port)) == 0:
            return True
    try:
        res = subprocess.run(["/usr/bin/systemctl", "is-active", name], capture_output=True, text=True)
        return res.stdout.strip() == "active"
    except Exception:
        return False

def get_system_status():
    zbx_active = check_service("zabbix-server")
    wz_active = check_service("wazuh-manager")
    admin_pass = "ยังไม่พบไฟล์รหัสผ่าน"
    if os.path.exists("/opt/zabbix-control/wazuh_admin_pass"):
        try:
            with open("/opt/zabbix-control/wazuh_admin_pass", "r", encoding="utf-8") as f:
                custom_pass = f.read().strip()
            if custom_pass:
                admin_pass = custom_pass
        except Exception:
            pass
    if admin_pass == "ยังไม่พบไฟล์รหัสผ่าน" and os.path.exists("/root/wazuh-install-files.tar"):
        try:
            out = subprocess.check_output(
                ["/usr/bin/tar", "-O", "-xf", "/root/wazuh-install-files.tar", "wazuh-install-files/wazuh-passwords.txt"],
                text=True
            )
            m = re.search(r"indexer_username:\s*'admin'\s*\n\s*indexer_password:\s*'([^']+)'", out)
            if m:
                admin_pass = m.group(1)
        except Exception:
            admin_pass = "ตรวจสอบด้วยคำสั่ง: tar -O -xvf /root/wazuh-install-files.tar wazuh-install-files/wazuh-passwords.txt"
    return zbx_active, wz_active, admin_pass

def login_required(f):
    @wraps(f)
    def decorated(*args, **kwargs):
        if not session.get("logged_in"):
            return redirect(url_for("login"))
        return f(*args, **kwargs)
    return decorated

def register_host_zabbix(cfg, hostname, agent_ip, template_name, group_name):
    api_url = f"http://{cfg['zbx_server_ip']}:{cfg['zbx_web_port']}/api_jsonrpc.php"
    def rpc(method, params, token=None):
        headers = {"Content-Type": "application/json-rpc"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        r = requests.post(api_url, json={"jsonrpc": "2.0", "method": method, "params": params, "id": 1}, headers=headers, timeout=10).json()
        if "error" in r:
            raise RuntimeError(f"Zabbix API Error ({method}): {r['error']}")
        return r["result"]

    token = rpc("user.login", {"username": cfg["zbx_api_user"], "password": cfg["zbx_api_pass"]})
    if rpc("host.get", {"filter": {"host": [hostname]}}, token):
        return f"Host '{hostname}' มีอยู่ในระบบ Zabbix แล้ว"

    groups = rpc("hostgroup.get", {"filter": {"name": [group_name]}}, token)
    if not groups:
        created = rpc("hostgroup.create", {"name": group_name}, token)
        group_id = created["groupids"][0]
    else:
        group_id = groups[0]["groupid"]

    templates = rpc("template.get", {"filter": {"host": [template_name]}}, token)
    if not templates:
        templates = rpc("template.get", {"filter": {"name": [template_name]}}, token)
    if not templates:
        raise RuntimeError(f"ไม่พบ Template '{template_name}'")

    rpc("host.create", {
        "host": hostname,
        "interfaces": [{"type": 1, "main": 1, "useip": 1, "ip": agent_ip, "dns": "", "port": "10050"}],
        "groups": [{"groupid": group_id}],
        "templates": [{"templateid": templates[0]["templateid"]}],
    }, token)
    return f"เพิ่ม Host '{hostname}' ({agent_ip}) เข้า Zabbix สำเร็จ"

def build_linux_script(cfg, panel_host, mode):
    zbx_prefix = cfg.get("zbx_linux_prefix", "Linux Agent").strip()
    wz_prefix = re.sub(r"[^a-zA-Z0-9._-]", "-", cfg.get("wazuh_linux_prefix", "Linux-Agent").strip())
    wz_ver = cfg.get("wazuh_agent_ver", "4.14.11").strip()
    wz_ip = cfg.get("wazuh_manager_ip", cfg["zbx_server_ip"]).strip()

    lines = ["#!/bin/bash", "set -e", 'RAW_HOST="$(hostname -s)"']

    if mode in ("zabbix", "both"):
        lines.append(f"""
echo ">>> [Zabbix] กำลังติดตั้ง Zabbix Agent 2..."
export NON_INTERACTIVE=1
export ZBX_SERVER_IP="{cfg['zbx_server_ip']}"
if [ -n "{zbx_prefix}" ]; then
  export AGENT_HOSTNAME="{zbx_prefix} - $RAW_HOST"
else
  export AGENT_HOSTNAME="$RAW_HOST"
fi
export INSTALL_PG_PLUGIN="n"
curl -fsSL "{cfg['url_linux_agent']}" | bash
AGENT_IP=$(hostname -I | awk '{{print $1}}')
curl -fsSL -X POST "http://{panel_host}/api/auto-register" \\
  -H "Content-Type: application/json" \\
  -d "{{\\"os\\":\\"linux\\",\\"hostname\\":\\"$AGENT_HOSTNAME\\",\\"ip\\":\\"$AGENT_IP\\"}}" || true
echo "[DONE] ลงทะเบียน Zabbix Host '$AGENT_HOSTNAME' ($AGENT_IP) เรียบร้อย!"
""")

    if mode in ("wazuh", "both"):
        lines.append(f"""
echo ">>> [Wazuh] กำลังติดตั้ง Wazuh Agent {wz_ver}..."
if systemctl is-active --quiet wazuh-manager 2>/dev/null; then
  echo "[SKIP] เครื่องนี้เป็น Wazuh Manager อยู่แล้ว (ID 000) ข้ามการลง Agent ทับ"
  exit 0
fi
if [ -n "{wz_prefix}" ]; then
  WZ_NAME="{wz_prefix}-$RAW_HOST"
else
  WZ_NAME="$RAW_HOST"
fi
if command -v rpm >/dev/null 2>&1; then
  curl -fsSL -o /tmp/wazuh-agent.rpm "https://packages.wazuh.com/4.x/yum/wazuh-agent-{wz_ver}-1.x86_64.rpm"
  WAZUH_MANAGER="{wz_ip}" WAZUH_AGENT_NAME="$WZ_NAME" rpm -Uvh --replacepkgs /tmp/wazuh-agent.rpm
  rm -f /tmp/wazuh-agent.rpm
elif command -v dpkg >/dev/null 2>&1; then
  curl -fsSL -o /tmp/wazuh-agent.deb "https://packages.wazuh.com/4.x/apt/pool/main/w/wazuh-agent/wazuh-agent_{wz_ver}-1_amd64.deb"
  WAZUH_MANAGER="{wz_ip}" WAZUH_AGENT_NAME="$WZ_NAME" dpkg -i /tmp/wazuh-agent.deb
  rm -f /tmp/wazuh-agent.deb
fi
systemctl daemon-reload
systemctl enable --now wazuh-agent
systemctl restart wazuh-agent
echo "[DONE] ติดตั้งและเชื่อมต่อ Wazuh Agent '$WZ_NAME' ไปยัง {wz_ip} เรียบร้อย!"
""")
    return "\n".join(lines)

def build_win_script(cfg, panel_host, mode):
    zbx_prefix = cfg.get("zbx_win_prefix", "Windows Agent").strip()
    wz_prefix = re.sub(r"[^a-zA-Z0-9._-]", "-", cfg.get("wazuh_win_prefix", "Windows-Agent").strip())
    wz_ver = cfg.get("wazuh_agent_ver", "4.14.11").strip()
    wz_ip = cfg.get("wazuh_manager_ip", cfg["zbx_server_ip"]).strip()

    lines = ['$ErrorActionPreference = "Stop"']

    if mode in ("zabbix", "both"):
        lines.append(f"""
Write-Host ">>> [Zabbix] กำลังติดตั้ง Zabbix Agent 2..." -ForegroundColor Cyan
$env:NON_INTERACTIVE = "1"
$env:ZBX_SERVER_IP   = "{cfg['zbx_server_ip']}"
$ZbxPrefix = "{zbx_prefix}"
if ($ZbxPrefix -ne "") {{
    $env:AGENT_HOSTNAME = "$ZbxPrefix - $env:COMPUTERNAME"
}} else {{
    $env:AGENT_HOSTNAME = $env:COMPUTERNAME
}}
irm "{cfg['url_win_agent']}?$(Get-Random)" | iex

$AgentIP = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object {{
    $_.InterfaceAlias -notmatch "Loopback" -and $_.IPAddress -notlike "169.254.*"
}} | Select-Object -First 1).IPAddress

$Body = @{{ os = "windows"; hostname = $env:AGENT_HOSTNAME; ip = $AgentIP }} | ConvertTo-Json
try {{
    Invoke-RestMethod -Uri "http://{panel_host}/api/auto-register" -Method Post -ContentType "application/json" -Body $Body | Out-Null
    Write-Host "[DONE] ลงทะเบียน Zabbix Host '$($env:AGENT_HOSTNAME)' ($AgentIP) เรียบร้อย!" -ForegroundColor Green
}} catch {{
    Write-Host "[WARN] ติดตั้ง Zabbix Agent สำเร็จ แต่ลงทะเบียนอัตโนมัติไม่สำเร็จ: $_" -ForegroundColor Yellow
}}
""")

    if mode in ("wazuh", "both"):
        lines.append(f"""
Write-Host ">>> [Wazuh] กำลังติดตั้ง Wazuh Agent {wz_ver}..." -ForegroundColor Cyan
$WzPrefix = "{wz_prefix}"
if ($WzPrefix -ne "") {{
    $WzName = "$WzPrefix-$env:COMPUTERNAME"
}} else {{
    $WzName = $env:COMPUTERNAME
}}
$MsiFile = "$env:TEMP\\wazuh-agent-{wz_ver}.msi"
Invoke-WebRequest -Uri "https://packages.wazuh.com/4.x/windows/wazuh-agent-{wz_ver}-1.msi" -OutFile $MsiFile
$Proc = Start-Process -FilePath "msiexec.exe" -ArgumentList "/i", "`"$MsiFile`"", "/qn", "/norestart", "WAZUH_MANAGER={wz_ip}", "WAZUH_AGENT_NAME=$WzName" -Wait -PassThru
if ($Proc.ExitCode -ne 0 -and $Proc.ExitCode -ne 3010) {{
    throw "Wazuh MSI installation failed (Exit Code: $($Proc.ExitCode))"
}}
Start-Service -Name "WazuhSvc" -ErrorAction SilentlyContinue
Restart-Service -Name "WazuhSvc" -ErrorAction SilentlyContinue
Remove-Item -Path $MsiFile -Force -ErrorAction SilentlyContinue
Write-Host "[DONE] ติดตั้งและเชื่อมต่อ Wazuh Agent '$WzName' ไปยัง {wz_ip} เรียบร้อย!" -ForegroundColor Green
""")
    return "\n".join(lines)

@app.route("/linux")
@app.route("/deploy/linux/<mode>")
def deploy_linux(mode="zabbix"):
    if mode not in ("zabbix", "wazuh", "both"):
        mode = "zabbix"
    return Response(build_linux_script(load_config(), request.host, mode), mimetype="text/plain")

@app.route("/win")
@app.route("/deploy/win/<mode>")
def deploy_win(mode="zabbix"):
    if mode not in ("zabbix", "wazuh", "both"):
        mode = "zabbix"
    return Response(build_win_script(load_config(), request.host, mode), mimetype="text/plain")

@app.route("/install-wazuh-server")
def install_wazuh_server_script():
    script = """#!/bin/bash
set -e
echo ">>> เริ่มติดตั้ง Wazuh 4.14 All-in-one Server..."
cd /root
curl -sO https://packages.wazuh.com/4.14/wazuh-install.sh
bash wazuh-install.sh -a -i
chmod 600 /root/wazuh-install-files.tar 2>/dev/null || true
firewall-cmd --permanent --add-port={443,1514,1515,55000}/tcp 2>/dev/null || true
firewall-cmd --reload 2>/dev/null || true
echo "[DONE] ติดตั้ง Wazuh Server เสร็จสมบูรณ์! รีเฟรชหน้า Web Control เพื่อดูรหัสผ่าน admin"
"""
    return Response(script, mimetype="text/plain")

@app.route("/install-zabbix-server")
def install_zabbix_server_script():
    script = """#!/bin/bash
set -e
export INSTALL_MODE="zabbix"
curl -fsSL https://raw.githubusercontent.com/mumjean172004-jpg/zabbix-auto-deploy/main/server.sh | bash
"""
    return Response(script, mimetype="text/plain")

@app.route("/api/auto-register", methods=["POST"])
def api_auto_register():
    data = request.json or {}
    cfg = load_config()
    os_type = data.get("os", "linux")
    hostname = data.get("hostname")
    ip = data.get("ip")
    if not hostname or not ip:
        return jsonify({"ok": False, "error": "missing hostname or ip"}), 400
    try:
        if os_type == "windows":
            msg = register_host_zabbix(cfg, hostname, ip, "Windows by Zabbix agent", "Windows servers")
        else:
            msg = register_host_zabbix(cfg, hostname, ip, "Linux by Zabbix agent", "Linux servers")
        return jsonify({"ok": True, "message": msg})
    except Exception as e:
        return jsonify({"ok": False, "error": str(e)}), 500

LOGIN_HTML = """
<!doctype html>
<html lang="th"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Login - Zabbix & Wazuh Control</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0f172a; color: #f8fafc; display: flex; justify-content: center; align-items: center; height: 100vh; margin: 0; }
  .card { background: #1e293b; padding: 2rem; border-radius: 12px; width: 340px; box-shadow: 0 10px 25px rgba(0,0,0,0.4); }
  h2 { margin-top: 0; color: #38bdf8; text-align: center; }
  input { width: 100%; padding: 10px; margin: 8px 0 16px; border-radius: 6px; border: 1px solid #334155; background: #0f172a; color: #fff; box-sizing: border-box; }
  button { width: 100%; padding: 10px; background: #0284c7; border: none; border-radius: 6px; color: white; font-weight: bold; cursor: pointer; }
  .err { color: #f87171; font-size: 0.9rem; margin-bottom: 10px; text-align: center; }
</style></head><body><div class="card"><h2>Zabbix & Wazuh Control</h2>
{% if error %}<div class="err">{{ error }}</div>{% endif %}
<form method="post"><label>Username</label><input type="text" name="username" required autofocus>
<label>Password</label><input type="password" name="password" required>
<button type="submit">เข้าสู่ระบบ</button></form></div></body></html>
"""

DASHBOARD_HTML = """
<!doctype html>
<html lang="th"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Zabbix & Wazuh Master Control</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 20px; }
  .container { max-width: 1020px; margin: auto; }
  .header { display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid #334155; padding-bottom: 12px; margin-bottom: 20px; flex-wrap: wrap; gap: 10px; }
  .header h1 { margin: 0; font-size: 1.4rem; color: #38bdf8; }
  .nav-links a { color: #38bdf8; margin-right: 14px; text-decoration: none; font-weight: 600; font-size: 0.9rem; }
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }
  @media (max-width: 768px) { .grid { grid-template-columns: 1fr; } }
  .box { background: #1e293b; padding: 18px; border-radius: 10px; border: 1px solid #334155; margin-bottom: 16px; }
  .box h3 { margin-top: 0; color: #7dd3fc; font-size: 1.05rem; border-bottom: 1px solid #334155; padding-bottom: 8px; }
  .tabs { display: flex; gap: 8px; margin-bottom: 14px; flex-wrap: wrap; }
  .tab-btn { background: #0f172a; color: #94a3b8; border: 1px solid #334155; padding: 8px 16px; border-radius: 6px; cursor: pointer; font-weight: bold; }
  .tab-btn.active { background: #0284c7; color: #fff; border-color: #38bdf8; }
  .tab-panel { display: none; }
  .tab-panel.active { display: block; }
  .cmd-row { display: flex; gap: 8px; margin-top: 6px; margin-bottom: 12px; }
  .cmd-box { flex: 1; background: #020617; color: #38bdf8; padding: 10px; border-radius: 6px; font-family: Consolas, monospace; font-size: 0.85rem; border: 1px solid #334155; overflow-x: auto; white-space: nowrap; }
  label { display: block; font-size: 0.85rem; margin-top: 10px; color: #94a3b8; }
  input { width: 100%; padding: 8px 10px; margin-top: 4px; border-radius: 6px; border: 1px solid #475569; background: #0f172a; color: #f8fafc; box-sizing: border-box; }
  button { padding: 9px 16px; border: none; border-radius: 6px; font-weight: bold; cursor: pointer; }
  .btn-copy { background: #0284c7; color: white; white-space: nowrap; }
  .btn-primary { background: #16a34a; color: white; }
  .btn-out { background: #dc2626; color: white !important; padding: 6px 12px; border-radius: 6px; }
  .badge-on { background: #16a34a; color: #fff; padding: 2px 8px; border-radius: 4px; font-size: 0.8rem; }
  .badge-off { background: #b45309; color: #fff; padding: 2px 8px; border-radius: 4px; font-size: 0.8rem; }
</style></head><body><div class="container">
  <div class="header">
    <h1>Zabbix 7.0 & Wazuh 4.14 Master Control</h1>
    <div class="nav-links">
      {% if zbx_active %}<a href="http://{{ cfg.zbx_server_ip }}:{{ cfg.zbx_web_port }}" target="_blank">เปิด Zabbix Web ↗</a>{% endif %}
      {% if wz_active %}<a href="https://{{ cfg.wazuh_manager_ip }}:{{ cfg.wazuh_dash_port }}" target="_blank">เปิด Wazuh Dashboard ↗</a>{% endif %}
      <a href="/logout" class="btn-out">ออกจากระบบ</a>
    </div>
  </div>

  <div class="box" style="border-color: #0284c7;">
    <h3>เลือกรูปแบบการติดตั้ง Agent บนเครื่องลูก (Zero-Touch ไม่ต้องใช้ SSH)</h3>
    <div class="tabs">
      <button class="tab-btn {% if default_tab == 'both' %}active{% endif %}" onclick="switchTab('both', this)">🚀 ติดตั้งรวม (Zabbix + Wazuh)</button>
      <button class="tab-btn {% if default_tab == 'zabbix' %}active{% endif %}" onclick="switchTab('zabbix', this)">📊 เฉพาะ Zabbix Agent</button>
      <button class="tab-btn {% if default_tab == 'wazuh' %}active{% endif %}" onclick="switchTab('wazuh', this)">🛡️ เฉพาะ Wazuh Agent</button>
    </div>

    <div id="panel-both" class="tab-panel {% if default_tab == 'both' %}active{% endif %}">
      <label>สำหรับเครื่องลูก Linux (ลงทั้ง Zabbix Agent 2 + Wazuh Agent):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_both_linux">curl -fsSL http://{{ panel_host }}/deploy/linux/both | bash</div>
        <button class="btn-copy" onclick="copyText('c_both_linux')">คัดลอก</button>
      </div>
      <label>สำหรับเครื่องลูก Windows (ลงทั้ง Zabbix Agent 2 + Wazuh Agent):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_both_win">irm http://{{ panel_host }}/deploy/win/both | iex</div>
        <button class="btn-copy" onclick="copyText('c_both_win')">คัดลอก</button>
      </div>
    </div>

    <div id="panel-zabbix" class="tab-panel {% if default_tab == 'zabbix' %}active{% endif %}">
      <label>สำหรับเครื่องลูก Linux (ลงเฉพาะ Zabbix Agent 2):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_zbx_linux">curl -fsSL http://{{ panel_host }}/deploy/linux/zabbix | bash</div>
        <button class="btn-copy" onclick="copyText('c_zbx_linux')">คัดลอก</button>
      </div>
      <label>สำหรับเครื่องลูก Windows (ลงเฉพาะ Zabbix Agent 2):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_zbx_win">irm http://{{ panel_host }}/deploy/win/zabbix | iex</div>
        <button class="btn-copy" onclick="copyText('c_zbx_win')">คัดลอก</button>
      </div>
    </div>

    <div id="panel-wazuh" class="tab-panel {% if default_tab == 'wazuh' %}active{% endif %}">
      <label>สำหรับเครื่องลูก Linux (ลงเฉพาะ Wazuh Agent):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_wz_linux">curl -fsSL http://{{ panel_host }}/deploy/linux/wazuh | bash</div>
        <button class="btn-copy" onclick="copyText('c_wz_linux')">คัดลอก</button>
      </div>
      <label>สำหรับเครื่องลูก Windows (ลงเฉพาะ Wazuh Agent):</label>
      <div class="cmd-row">
        <div class="cmd-box" id="c_wz_win">irm http://{{ panel_host }}/deploy/win/wazuh | iex</div>
        <button class="btn-copy" onclick="copyText('c_wz_win')">คัดลอก</button>
      </div>
    </div>
  </div>

  <div class="grid">
    <div class="box">
      <h3>สถานะ Zabbix Server:
        {% if zbx_active %}<span class="badge-on">Active</span>{% else %}<span class="badge-off">Not Installed</span>{% endif %}
      </h3>
      {% if zbx_active %}
        <p style="font-size:0.9rem; margin:8px 0;">เข้าใช้งาน Zabbix Web (User: <b>Admin</b> / Pass: <b>zabbix</b>)</p>
      {% else %}
        <label>ติดตั้ง Zabbix 7.0 Server เพิ่มบนเครื่องนี้:</label>
        <div class="cmd-row">
          <div class="cmd-box" id="c_srv_zbx">curl -fsSL http://{{ panel_host }}/install-zabbix-server | bash</div>
          <button class="btn-copy" onclick="copyText('c_srv_zbx')">คัดลอก</button>
        </div>
      {% endif %}
    </div>

    <div class="box">
      <h3>สถานะ Wazuh Server:
        {% if wz_active %}<span class="badge-on">Active</span>{% else %}<span class="badge-off">Not Installed</span>{% endif %}
      </h3>
      {% if wz_active %}
        <p style="font-size:0.9rem; margin:8px 0;">รหัสผ่าน Wazuh Dashboard (User: <b>admin</b>): <code style="background:#020617; padding:3px 6px; border-radius:4px; color:#4ade80;">{{ wz_pass }}</code></p>
      {% else %}
        <label>ติดตั้ง Wazuh 4.14 Server เพิ่ม (RAM 8GB+ / Disk 50GB+):</label>
        <div class="cmd-row">
          <div class="cmd-box" id="c_srv_wz">curl -fsSL http://{{ panel_host }}/install-wazuh-server | bash</div>
          <button class="btn-copy" onclick="copyText('c_srv_wz')">คัดลอก</button>
        </div>
      {% endif %}
    </div>
  </div>

  <div class="box">
    <h3>ตั้งค่าระบบ & รูปแบบชื่อ Host</h3>
    <div class="grid">
      <div>
        <label>Zabbix Server IP</label>
        <input type="text" id="zbx_server_ip" value="{{ cfg.zbx_server_ip }}">
      </div>
      <div style="display:grid; grid-template-columns: 1fr 1fr 1fr; gap:8px;">
        <div><label>Zabbix Port</label><input type="text" id="zbx_web_port" value="{{ cfg.zbx_web_port }}"></div>
        <div><label>API User</label><input type="text" id="zbx_api_user" value="{{ cfg.zbx_api_user }}"></div>
        <div><label>API Pass</label><input type="password" id="zbx_api_pass" value="{{ cfg.zbx_api_pass }}"></div>
      </div>
    </div>
    <div class="grid">
      <div><label>คำนำหน้าชื่อ Zabbix Linux (เช่น Linux Agent)</label><input type="text" id="zbx_linux_prefix" value="{{ cfg.zbx_linux_prefix }}"></div>
      <div><label>คำนำหน้าชื่อ Zabbix Windows (เช่น Windows Agent)</label><input type="text" id="zbx_win_prefix" value="{{ cfg.zbx_win_prefix }}"></div>
    </div>
    <hr style="border:0; border-top:1px solid #334155; margin:14px 0;">
    <div class="grid">
      <div><label>Wazuh Manager IP (ใส่ IP เดียวกับ Server หรือแยกเครื่องได้)</label><input type="text" id="wazuh_manager_ip" value="{{ cfg.wazuh_manager_ip }}"></div>
      <div style="display:grid; grid-template-columns: 1fr 1fr; gap:8px;">
        <div><label>Dashboard Port</label><input type="text" id="wazuh_dash_port" value="{{ cfg.wazuh_dash_port }}"></div>
        <div><label>Agent Version</label><input type="text" id="wazuh_agent_ver" value="{{ cfg.wazuh_agent_ver }}"></div>
      </div>
    </div>
    <div class="grid">
      <div><label>คำนำหน้าชื่อ Wazuh Linux (ห้ามเว้นวรรค เช่น Linux-Agent)</label><input type="text" id="wazuh_linux_prefix" value="{{ cfg.wazuh_linux_prefix }}"></div>
      <div><label>คำนำหน้าชื่อ Wazuh Windows (ห้ามเว้นวรรค เช่น Windows-Agent)</label><input type="text" id="wazuh_win_prefix" value="{{ cfg.wazuh_win_prefix }}"></div>
    </div>
    <div class="grid">
      <div><label>Linux Zabbix Script (.sh)</label><input type="text" id="url_linux_agent" value="{{ cfg.url_linux_agent }}"></div>
      <div><label>Windows Zabbix Script (.ps1)</label><input type="text" id="url_win_agent" value="{{ cfg.url_win_agent }}"></div>
    </div>
    <div style="margin-top:14px;">
      <button class="btn-primary" onclick="saveCfg()">💾 บันทึกการตั้งค่าทั้งหมด</button>
    </div>
  </div>
</div>
<script>
function switchTab(mode, btn) {
  document.querySelectorAll('.tab-btn').forEach(b => b.classList.remove('active'));
  document.querySelectorAll('.tab-panel').forEach(p => p.classList.remove('active'));
  btn.classList.add('active');
  document.getElementById('panel-' + mode).classList.add('active');
}
function copyText(id) {
  const txt = document.getElementById(id).textContent;
  navigator.clipboard.writeText(txt);
  alert("คัดลอกคำสั่งแล้ว:\n" + txt);
}
async function saveCfg() {
  const fields = [
    "zbx_server_ip", "zbx_web_port", "zbx_api_user", "zbx_api_pass",
    "zbx_linux_prefix", "zbx_win_prefix",
    "wazuh_manager_ip", "wazuh_dash_port", "wazuh_agent_ver",
    "wazuh_linux_prefix", "wazuh_win_prefix",
    "url_linux_agent", "url_win_agent"
  ];
  const payload = {};
  fields.forEach(k => payload[k] = document.getElementById(k).value.trim());
  const res = await fetch("/api/save", {
    method: "POST", headers: {"Content-Type": "application/json"},
    body: JSON.stringify(payload)
  });
  if (res.ok) alert("บันทึกการตั้งค่าเรียบร้อยแล้ว");
}
</script></body></html>
"""

@app.route("/login", methods=["GET", "POST"])
def login():
    error = None
    if request.method == "POST":
        if request.form.get("username") == PANEL_USER and request.form.get("password") == PANEL_PASS:
            session["logged_in"] = True
            return redirect(url_for("index"))
        error = "Username หรือ Password ไม่ถูกต้อง"
    return render_template_string(LOGIN_HTML, error=error)

@app.route("/logout")
def logout():
    session.clear()
    return redirect(url_for("login"))

@app.route("/")
@login_required
def index():
    zbx_active, wz_active, wz_pass = get_system_status()
    if zbx_active and wz_active:
        default_tab = "both"
    elif wz_active and not zbx_active:
        default_tab = "wazuh"
    else:
        default_tab = "zabbix"
    return render_template_string(
        DASHBOARD_HTML,
        cfg=load_config(),
        panel_host=request.host,
        zbx_active=zbx_active,
        wz_active=wz_active,
        wz_pass=wz_pass,
        default_tab=default_tab,
    )

@app.route("/api/save", methods=["POST"])
@login_required
def api_save():
    data = request.json
    cfg = load_config()
    for k in DEFAULT_CONFIG.keys():
        if k in data:
            cfg[k] = data[k]
    save_config(cfg)
    return jsonify({"ok": True})

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PANEL_PORT", "5000")))
PYEOF

# 5. สร้าง Systemd Service และเปิดพอร์ต Firewall ตามโหมดที่เลือก
echo "[STEP 5/5] ตั้งค่า Service และ Firewall..."
cat <<EOF > /etc/systemd/system/zabbix-control.service
[Unit]
Description=Zabbix & Wazuh Master Control Web Panel
After=network.target

[Service]
Type=simple
WorkingDirectory=/opt/zabbix-control
Environment="PANEL_PORT=$PANEL_PORT"
Environment="PANEL_USER=$PANEL_USER"
Environment="PANEL_PASS=$PANEL_PASS"
ExecStart=/usr/bin/python3 /opt/zabbix-control/app.py
Restart=always

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now zabbix-control
systemctl restart zabbix-control

firewall-cmd --permanent --add-port=${PANEL_PORT}/tcp 2>/dev/null || true
if [ "$INSTALL_ZABBIX" = "y" ]; then
  firewall-cmd --permanent --add-port=${WEB_PORT}/tcp 2>/dev/null || true
  firewall-cmd --permanent --add-port=10051/tcp 2>/dev/null || true
fi
if [ "$INSTALL_WAZUH" = "y" ]; then
  firewall-cmd --permanent --add-port={443,1514,1515,55000}/tcp 2>/dev/null || true
fi
firewall-cmd --reload 2>/dev/null || true

echo "============================================================"
echo "  ติดตั้งระบบเสร็จสมบูรณ์! (โหมด: $INSTALL_MODE)"
echo "  - Web Control Panel   : http://$SERVER_IP:$PANEL_PORT ($PANEL_USER / $PANEL_PASS)"
if [ "$INSTALL_ZABBIX" = "y" ]; then
  echo "  - Zabbix Web Frontend : http://$SERVER_IP:$WEB_PORT (Admin / zabbix)"
  echo "  - Zabbix DB Password  : $DB_PASS (user: zabbix, db: zabbix)"
fi
if [ "$INSTALL_WAZUH" = "y" ]; then
  if [ -n "$WAZUH_PASS" ]; then
    echo "  - Wazuh Dashboard     : https://$SERVER_IP:443 (admin / $WAZUH_PASS)"
  else
    echo "  - Wazuh Dashboard     : https://$SERVER_IP:443 (ดูรหัสผ่านในหน้า Web Control)"
  fi
fi
echo "============================================================"
