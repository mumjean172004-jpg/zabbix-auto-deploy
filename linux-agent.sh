#!/bin/bash
set -e

if [ "$EUID" -ne 0 ]; then
  echo "[ERROR] กรุณารันสคริปต์ด้วยสิทธิ์ root"
  exit 1
fi

NON_INTERACTIVE="${NON_INTERACTIVE:-0}"
ZBX_SERVER_IP="${ZBX_SERVER_IP:-10.10.10.178}"
AGENT_HOSTNAME="${AGENT_HOSTNAME:-$(hostname)}"
LISTEN_PORT="${LISTEN_PORT:-10050}"
INSTALL_PG_PLUGIN="${INSTALL_PG_PLUGIN:-n}"

if [ "$NON_INTERACTIVE" != "1" ]; then
  echo "============================================================"
  echo "  Zabbix 7.0 LTS Agent 2 Auto-Installer (Oracle Linux 8/9)"
  echo "============================================================"
  read -p "1. Zabbix Server IP [$ZBX_SERVER_IP]: " input_srv
  ZBX_SERVER_IP="${input_srv:-$ZBX_SERVER_IP}"

  read -p "2. Linux Agent Hostname [$AGENT_HOSTNAME]: " input_host
  AGENT_HOSTNAME="${input_host:-$AGENT_HOSTNAME}"

  read -p "3. ติดตั้งปลั๊กอิน PostgreSQL หรือไม่? (y/n) [$INSTALL_PG_PLUGIN]: " input_pg
  INSTALL_PG_PLUGIN="${input_pg:-$INSTALL_PG_PLUGIN}"
fi

echo "[STEP 1/4] เพิ่ม Zabbix 7.0 LTS Repository..."
rpm -Uvh --force https://repo.zabbix.com/zabbix/7.0/oracle/$(rpm -E %{rhel})/x86_64/zabbix-release-latest-7.0.el$(rpm -E %{rhel}).noarch.rpm
dnf clean all

echo "[STEP 2/4] ติดตั้ง Zabbix Agent 2..."
PACKAGES="zabbix-agent2 zabbix-agent2-plugin-mongodb zabbix-agent2-plugin-mssql"
if [[ "$INSTALL_PG_PLUGIN" =~ ^[Yy]$ ]]; then
  PACKAGES="$PACKAGES zabbix-agent2-plugin-postgresql"
fi
dnf install -y $PACKAGES

echo "[STEP 3/4] ตั้งค่า /etc/zabbix/zabbix_agent2.conf..."
cp -n /etc/zabbix/zabbix_agent2.conf /etc/zabbix/zabbix_agent2.conf.bak
sed -i "s/^Server=.*/Server=$ZBX_SERVER_IP/" /etc/zabbix/zabbix_agent2.conf
sed -i "s/^ServerActive=.*/ServerActive=$ZBX_SERVER_IP/" /etc/zabbix/zabbix_agent2.conf
sed -i "s/^Hostname=.*/Hostname=$AGENT_HOSTNAME/" /etc/zabbix/zabbix_agent2.conf
sed -i "s/^# ListenPort=.*/ListenPort=$LISTEN_PORT/" /etc/zabbix/zabbix_agent2.conf

echo "[STEP 4/4] เปิดพอร์ต $LISTEN_PORT/tcp และเริ่มการทำงาน..."
firewall-cmd --permanent --add-port=${LISTEN_PORT}/tcp 2>/dev/null || true
firewall-cmd --reload 2>/dev/null || true
systemctl enable --now zabbix-agent2
systemctl restart zabbix-agent2

AGENT_IP=$(hostname -I | awk '{print $1}')
echo "============================================================"
echo "[DONE] ติดตั้ง Linux Agent 2 สำเร็จ!"
echo "  - Hostname : $AGENT_HOSTNAME"
echo "  - IP:Port  : $AGENT_IP:$LISTEN_PORT"
echo "============================================================"
