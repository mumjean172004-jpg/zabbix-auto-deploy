#!/bin/bash
set -e

# ==============================================================================
# Zabbix 7.0 LTS Server + Web Control Panel (Pull & API Auto-Register)
# ==============================================================================

if [ "$EUID" -ne 0 ]; then
  echo "[ERROR] กรุณารันสคริปต์ด้วยสิทธิ์ root (sudo -i)"
  exit 1
fi

DB_PASS="${DB_PASS:-Zabbix@2026}"
WEB_PORT="${WEB_PORT:-8080}"
PANEL_PORT="${PANEL_PORT:-5000}"
PANEL_USER="${PANEL_USER:-admin}"
PANEL_PASS="${PANEL_PASS:-zabbix}"
SERVER_IP=$(hostname -I | awk '{print $1}')

echo "============================================================"
echo "  ติดตั้ง Zabbix 7.0 LTS Server + Web Control Panel"
echo "  Server IP: $SERVER_IP | Zabbix Web: $WEB_PORT \vert{} Panel:$PANEL_PORT"
echo "============================================================"

# 1. ตั้งค่า SELinux เป็น permissive
setenforce 0 2>/dev/null || true
sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config

# 2. ติดตั้ง PostgreSQL 15
echo "[STEP 1/6] ติดตั้งฐานข้อมูล PostgreSQL 15..."
dnf install -y https://download.postgresql.org/pub/repos/yum/reporpms/EL-$(rpm -E %{rhel})-x86_64/pgdg-redhat-repo-latest.noarch.rpm 2>/dev/null || true
dnf -qy module disable postgresql 2>/dev/null || true
dnf install -y postgresql15-server postgresql15
if [ ! -f /var/lib/pgsql/15/data/PG_VERSION ]; then
  /usr/pgsql-15/bin/postgresql-15-setup initdb
fi
systemctl enable --now postgresql-15

su - postgres -c "psql -tc \"SELECT 1 FROM pg_roles WHERE rolname='zabbix'\" | grep -q 1 || psql -c \"CREATE USER zabbix WITH PASSWORD '$DB_PASS';\""
su - postgres -c "psql -tc \"SELECT 1 FROM pg_database WHERE datname='zabbix'\" | grep -q 1 || psql -c \"CREATE DATABASE zabbix OWNER zabbix;\""

# 3. ติดตั้ง Zabbix 7.0 LTS Server, Web Frontend และ Agent 2 (บังคับใช้ PHP 8.2)
echo "[STEP 2/6] ติดตั้งแพ็กเกจ Zabbix 7.0 LTS และ PHP 8.2..."
dnf module reset php -y 2>/dev/null || true
dnf module enable php:8.2 -y 2>/dev/null || true
rpm -Uvh --force https://repo.zabbix.com/zabbix/7.0/oracle/$(rpm -E \%{rhel})/x86_64/zabbix-release-latest-7.0.el$(rpm -E %{rhel}).noarch.rpm
dnf clean all
dnf install -y zabbix-server-pgsql zabbix-web-pgsql zabbix-nginx-conf zabbix-sql-scripts zabbix-selinux-policy zabbix-agent2

TABLE_COUNT=$(su - postgres -c "psql -d zabbix -tAc \"SELECT count(*) FROM information_schema.tables WHERE table_schema='public';\"")
if [ "$TABLE_COUNT" -eq "0" ]; then
  echo "[STEP 3/6] นำเข้าโครงสร้างฐานข้อมูล Zabbix..."
  zcat /usr/share/zabbix-sql-scripts/postgresql/server.sql.gz | sudo -u zabbix psql zabbix
fi

sed -i 's/ident/md5/g; s/peer/trust/g' /var/lib/pgsql/15/data/pg_hba.conf
systemctl restart postgresql-15

sed -i "s/^# DBPassword=.*/DBPassword=$DB_PASS/" /etc/zabbix/zabbix_server.conf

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

sed -i 's|^;php_value[date.timezone].*|php_value[date.timezone] = Asia/Bangkok|' /etc/php-fpm.d/zabbix.conf

systemctl enable --now zabbix-server zabbix-agent2 nginx php-fpm
systemctl restart zabbix-server zabbix-agent2 nginx php-fpm

# 4. ติดตั้ง Web Control Panel (Pull Mode + Auto-Register API)
echo "[STEP 4/6] ติดตั้ง Zabbix Web Control Panel (พอร์ต $PANEL_PORT)..."
dnf install -y python3 python3-pip
python3 -m pip install --upgrade pip -q
python3 -m pip install flask requests -q

mkdir -p /opt/zabbix-control

cat <<'PYEOF' > /opt/zabbix-control/app.py
import json
import os
from functools import wraps
from flask import Flask, request, jsonify, session, redirect, url_for, render_template_string, Response
import requests

app = Flask(__name__)
app.secret_key = os.environ.get("PANEL_SECRET", "zbx-master-secret-2026")

PANEL_USER = os.environ.get("PANEL_USER", "admin")
PANEL_PASS = os.environ.get("PANEL_PASS", "zabbix")
CONFIG_FILE = "/opt/zabbix-control/config.json"

DEFAULT_CONFIG = {
    "url_linux_agent": "https://raw.githubusercontent.com/mumjean172004-jpg/zabbix-auto-deploy/main/linux-agent.sh",
    "url_win_agent": "https://raw.githubusercontent.com/mumjean172004-jpg/zabbix-auto-deploy/main/windows-agent.ps1",
    "zbx_server_ip": os.popen("hostname -I | awk '{print $1}'").read().strip() or "10.10.10.178",
    "zbx_web_port": "8080",
    "zbx_api_user": "Admin",
    "zbx_api_pass": "zabbix",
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
        return f"Host '{hostname}' มีอยู่ในระบบแล้ว"

    groups = rpc("hostgroup.get", {"filter": {"name": [group_name]}}, token)
    templates = rpc("template.get", {"filter": {"host": [template_name]}}, token)
    if not groups or not templates:
        raise RuntimeError(f"ไม่พบ Group '{group_name}' หรือ Template '{template_name}'")

    rpc("host.create", {
        "host": hostname,
        "interfaces": [{"type": 1, "main": 1, "useip": 1, "ip": agent_ip, "dns": "", "port": "10050"}],
        "groups": [{"groupid": groups[0]["groupid"]}],
        "templates": [{"templateid": templates[0]["templateid"]}],
    }, token)
    return f"เพิ่ม Host '{hostname}' ({agent_ip}) สำเร็จ"

@app.route("/linux")
def pull_linux():
    cfg = load_config()
    panel_host = request.host
    script = f"""#!/bin/bash
set -e
export NON_INTERACTIVE=1
export ZBX_SERVER_IP="{cfg['zbx_server_ip']}"
export AGENT_HOSTNAME="$(hostname)"
export INSTALL_PG_PLUGIN="n"

curl -fsSL "{cfg['url_linux_agent']}" | bash

AGENT_IP=$(hostname -I | awk '{{print $1}}')
curl -fsSL -X POST "http://{panel_host}/api/auto-register" \\
  -H "Content-Type: application/json" \\
  -d "{{\\"os\\":\\"linux\\",\\"hostname\\":\\"$AGENT_HOSTNAME\\",\\"ip\\":\\"$AGENT_IP\\"}}" || true
echo "[DONE] ลงทะเบียน Host $AGENT_HOSTNAME ($AGENT_IP) เข้าสู่ Zabbix เรียบร้อย!"
"""
    return Response(script, mimetype="text/plain")

@app.route("/win")
def pull_windows():
    cfg = load_config()
    panel_host = request.host
    script = f"""$ErrorActionPreference = "Stop"
$env:NON_INTERACTIVE = "1"
$env:
