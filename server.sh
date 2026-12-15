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
echo "  Server IP: $SERVER_IP | Zabbix Web: $WEB_PORT | Panel: $PANEL_PORT"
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

# 3. ติดตั้ง Zabbix 7.0 LTS Server, Web Frontend และ Agent 2
echo "[STEP 2/6] ติดตั้งแพ็กเกจ Zabbix 7.0 LTS..."
rpm -Uvh --force https://repo.zabbix.com/zabbix/7.0/oracle/$(rpm -E %{rhel})/x86_64/zabbix-release-latest-7.0.el$(rpm -E %{rhel}).noarch.rpm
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

sed -i 's|^;php_value\[date.timezone\].*|php_value[date.timezone] = Asia/Bangkok|' /etc/php-fpm.d/zabbix.conf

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
$env:ZBX_SERVER_IP   = "{cfg['zbx_server_ip']}"
$env:AGENT_HOSTNAME  = $env:COMPUTERNAME

irm "{cfg['url_win_agent']}?$(Get-Random)" | iex

$AgentIP = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object {{
    $_.InterfaceAlias -notmatch "Loopback" -and $_.IPAddress -notlike "169.254.*"
}} | Select-Object -First 1).IPAddress

$Body = @{{ os = "windows"; hostname = $env:COMPUTERNAME; ip = $AgentIP }} | ConvertTo-Json
try {{
    Invoke-RestMethod -Uri "http://{panel_host}/api/auto-register" -Method Post -ContentType "application/json" -Body $Body | Out-Null
    Write-Host "[DONE] ลงทะเบียน Host $env:COMPUTERNAME ($AgentIP) เข้าสู่ Zabbix เรียบร้อย!" -ForegroundColor Green
}} catch {{
    Write-Host "[WARN] ติดตั้ง Agent สำเร็จ แต่ส่งข้อมูลลงทะเบียนอัตโนมัติไม่สำเร็จ: $_" -ForegroundColor Yellow
}}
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
<title>Login - Zabbix Master Control</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0f172a; color: #f8fafc; display: flex; justify-content: center; align-items: center; height: 100vh; margin: 0; }
  .card { background: #1e293b; padding: 2rem; border-radius: 12px; width: 340px; box-shadow: 0 10px 25px rgba(0,0,0,0.4); }
  h2 { margin-top: 0; color: #38bdf8; text-align: center; }
  input { width: 100%; padding: 10px; margin: 8px 0 16px; border-radius: 6px; border: 1px solid #334155; background: #0f172a; color: #fff; box-sizing: border-box; }
  button { width: 100%; padding: 10px; background: #0284c7; border: none; border-radius: 6px; color: white; font-weight: bold; cursor: pointer; }
  .err { color: #f87171; font-size: 0.9rem; margin-bottom: 10px; text-align: center; }
</style></head><body><div class="card"><h2>Zabbix Master Control</h2>
{% if error %}<div class="err">{{ error }}</div>{% endif %}
<form method="post"><label>Username</label><input type="text" name="username" required autofocus>
<label>Password</label><input type="password" name="password" required>
<button type="submit">เข้าสู่ระบบ</button></form></div></body></html>
"""

DASHBOARD_HTML = """
<!doctype html>
<html lang="th"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Zabbix 7.0 Master Control</title>
<style>
  body { font-family: system-ui, sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 20px; }
  .container { max-width: 960px; margin: auto; }
  .header { display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid #334155; padding-bottom: 12px; margin-bottom: 20px; }
  .header h1 { margin: 0; font-size: 1.4rem; color: #38bdf8; }
  .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; }
  @media (max-width: 768px) { .grid { grid-template-columns: 1fr; } }
  .box { background: #1e293b; padding: 16px; border-radius: 10px; border: 1px solid #334155; margin-bottom: 16px; }
  .box h3 { margin-top: 0; color: #7dd3fc; font-size: 1rem; border-bottom: 1px solid #334155; padding-bottom: 8px; }
  .cmd-row { display: flex; gap: 8px; margin-top: 8px; }
  .cmd-box { flex: 1; background: #020617; color: #38bdf8; padding: 10px; border-radius: 6px; font-family: Consolas, monospace; font-size: 0.85rem; border: 1px solid #334155; overflow-x: auto; white-space: nowrap; }
  label { display: block; font-size: 0.85rem; margin-top: 10px; color: #94a3b8; }
  input { width: 100%; padding: 8px 10px; margin-top: 4px; border-radius: 6px; border: 1px solid #475569; background: #0f172a; color: #f8fafc; box-sizing: border-box; }
  button { padding: 9px 16px; border: none; border-radius: 6px; font-weight: bold; cursor: pointer; }
  .btn-copy { background: #0284c7; color: white; white-space: nowrap; }
  .btn-primary { background: #16a34a; color: white; }
  .btn-out { background: #dc2626; color: white; text-decoration: none; padding: 6px 12px; border-radius: 6px; font-size: 0.85rem; }
</style></head><body><div class="container">
  <div class="header">
    <h1>Zabbix 7.0 LTS Master Control</h1>
    <div>
      <a href="http://{{ cfg.zbx_server_ip }}:{{ cfg.zbx_web_port }}" target="_blank" style="color:#38bdf8; margin-right:15px;">เปิดหน้าเว็บ Zabbix ↗</a>
      <a href="/logout" class="btn-out">ออกจากระบบ</a>
    </div>
  </div>

  <div class="box" style="border-color: #0284c7;">
    <h3>คำสั่งติดตั้ง Agent อัตโนมัติ (ก๊อปปี้ไปวางในเครื่องลูก — ไม่ต้องใช้ SSH)</h3>
    <label>สำหรับเครื่องลูก Linux (Oracle Linux / RHEL / Rocky) — วางใน Terminal (root):</label>
    <div class="cmd-row">
      <div class="cmd-box" id="cmd_linux">curl -fsSL http://{{ panel_host }}/linux | bash</div>
      <button class="btn-copy" onclick="copyText('cmd_linux')">คัดลอก</button>
    </div>
    <label>สำหรับเครื่องลูก Windows (Server / 10 / 11) — วางใน PowerShell (Admin):</label>
    <div class="cmd-row">
      <div class="cmd-box" id="cmd_win">irm http://{{ panel_host }}/win | iex</div>
      <button class="btn-copy" onclick="copyText('cmd_win')">คัดลอก</button>
    </div>
  </div>

  <div class="box">
    <h3>ตั้งค่าพื้นฐาน & ลิงก์สคริปต์ GitHub</h3>
    <div class="grid">
      <div>
        <label>Zabbix Server IP</label>
        <input type="text" id="zbx_server_ip" value="{{ cfg.zbx_server_ip }}">
      </div>
      <div style="display:grid; grid-template-columns: 1fr 1fr 1fr; gap:8px;">
        <div><label>Web Port</label><input type="text" id="zbx_web_port" value="{{ cfg.zbx_web_port }}"></div>
        <div><label>Zabbix User</label><input type="text" id="zbx_api_user" value="{{ cfg.zbx_api_user }}"></div>
        <div><label>Zabbix Pass</label><input type="password" id="zbx_api_pass" value="{{ cfg.zbx_api_pass }}"></div>
      </div>
    </div>
    <div class="grid">
      <div><label>Linux Agent Script (.sh)</label><input type="text" id="url_linux_agent" value="{{ cfg.url_linux_agent }}"></div>
      <div><label>Windows Agent Script (.ps1)</label><input type="text" id="url_win_agent" value="{{ cfg.url_win_agent }}"></div>
    </div>
    <div style="margin-top:14px;">
      <button class="btn-primary" onclick="saveCfg()">💾 บันทึกการตั้งค่า</button>
    </div>
  </div>
</div>
<script>
function copyText(id) {
  const txt = document.getElementById(id).textContent;
  navigator.clipboard.writeText(txt);
  alert("คัดลอกคำสั่งแล้ว:\n" + txt);
}
async function saveCfg() {
  const payload = {
    zbx_server_ip: document.getElementById("zbx_server_ip").value.trim(),
    zbx_web_port: document.getElementById("zbx_web_port").value.trim(),
    zbx_api_user: document.getElementById("zbx_api_user").value.trim(),
    zbx_api_pass: document.getElementById("zbx_api_pass").value,
    url_linux_agent: document.getElementById("url_linux_agent").value.trim(),
    url_win_agent: document.getElementById("url_win_agent").value.trim(),
  };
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
    return render_template_string(DASHBOARD_HTML, cfg=load_config(), panel_host=request.host)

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

# 5. สร้าง Systemd Service ให้ Web Control Panel รันอัตโนมัติ
echo "[STEP 5/6] ตั้งค่า Service สำหรับ Web Control Panel..."
cat <<EOF > /etc/systemd/system/zabbix-control.service
[Unit]
Description=Zabbix 7.0 Master Control Web Panel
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

# 6. เปิดพอร์ต Firewall
echo "[STEP 6/6] เปิดพอร์ต $WEB_PORT, $PANEL_PORT และ 10051 บน Firewall..."
firewall-cmd --permanent --add-port=${WEB_PORT}/tcp 2>/dev/null || true
firewall-cmd --permanent --add-port=${PANEL_PORT}/tcp 2>/dev/null || true
firewall-cmd --permanent --add-port=10051/tcp 2>/dev/null || true
firewall-cmd --reload 2>/dev/null || true

echo "============================================================"
echo "  ติดตั้ง Zabbix 7.0 LTS Server + Web Control Panel สำเร็จ!"
echo "  1. Zabbix Web Frontend : http://$SERVER_IP:$WEB_PORT (Admin / zabbix)"
echo "  2. Web Control Panel   : http://$SERVER_IP:$PANEL_PORT ($PANEL_USER / $PANEL_PASS)"
echo "============================================================"
