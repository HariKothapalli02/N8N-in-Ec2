#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# n8n Hosting Setup Script for AWS EC2 (Ubuntu 22.04 / 24.04 LTS)
# Stack: Node.js 22 LTS + n8n + PM2 + Nginx + Let's Encrypt (Certbot)
#
# Usage:
#   chmod +x setup-n8n-ec2.sh
#   ./setup-n8n-ec2.sh
#
# Optional overrides:
#   DOMAIN=n8n.harikothapalli.space TIMEZONE=Asia/Kolkata SSL_EMAIL=harikothapalli555@gmail.com ./setup-n8n-ec2.sh
# ==============================================================================

DOMAIN="${DOMAIN:-n8n.harikothapalli.space}"
N8N_PORT="${N8N_PORT:-5678}"
TIMEZONE="${TIMEZONE:-Asia/Kolkata}"
SSL_EMAIL="${SSL_EMAIL:-harikothapalli555@gmail.com}"
ENABLE_SWAP="${ENABLE_SWAP:-true}"
ENABLE_UFW="${ENABLE_UFW:-true}"

echo "============================================================"
echo " Starting n8n setup for domain: ${DOMAIN}"
echo "============================================================"

# ------------------------------------------------------------------------------
# 1. System Update & Base Dependencies
# ------------------------------------------------------------------------------
echo "[1/7] Updating system packages..."
sudo apt-get update -y
sudo apt-get upgrade -y
sudo apt-get install -y curl build-essential dnsutils

# ------------------------------------------------------------------------------
# 2. Optional 2 GB Swap (prevents OOM on t2.micro / t3.micro instances)
# ------------------------------------------------------------------------------
if [[ "${ENABLE_SWAP}" == "true" ]]; then
  if ! swapon --show | grep -q '/swapfile'; then
    echo "[2/7] Creating 2 GB swap file..."
    sudo fallocate -l 2G /swapfile
    sudo chmod 600 /swapfile
    sudo mkswap /swapfile
    sudo swapon /swapfile
    if ! grep -q '^/swapfile ' /etc/fstab; then
      echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab > /dev/null
    fi
  else
    echo "[2/7] Swap file already active, skipping."
  fi
else
  echo "[2/7] Swap creation disabled, skipping."
fi

# ------------------------------------------------------------------------------
# 3. Install Node.js 22 LTS
# ------------------------------------------------------------------------------
echo "[3/7] Installing Node.js 22 LTS..."
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt-get install -y nodejs
echo "Node version: $(node -v) | npm version: $(npm -v)"

# ------------------------------------------------------------------------------
# 4. Install n8n & PM2 Globally
# ------------------------------------------------------------------------------
echo "[4/7] Installing n8n and PM2..."
sudo npm install -g n8n pm2
echo "n8n version: $(n8n --version) | PM2 version: $(pm2 -v)"

# ------------------------------------------------------------------------------
# 5. Configure & Start n8n with PM2
# ------------------------------------------------------------------------------
echo "[5/7] Configuring PM2 ecosystem for n8n..."
mkdir -p "${HOME}/n8n-config"

cat << EOF > "${HOME}/n8n-config/ecosystem.config.js"
module.exports = {
  apps: [
    {
      name: "n8n",
      script: "n8n",
      args: "start",
      env: {
        N8N_HOST: "${DOMAIN}",
        N8N_PORT: ${N8N_PORT},
        N8N_PROTOCOL: "https",
        WEBHOOK_URL: "https://${DOMAIN}/",
        N8N_PROXY_HOPS: 1,
        GENERIC_TIMEZONE: "${TIMEZONE}",
      },
    },
  ],
};
EOF

if pm2 describe n8n > /dev/null 2>&1; then
  pm2 restart "${HOME}/n8n-config/ecosystem.config.js" --update-env
else
  pm2 start "${HOME}/n8n-config/ecosystem.config.js"
fi

pm2 save

# Configure PM2 to auto-start on EC2 reboot
sudo env PATH="$PATH:/usr/bin" pm2 startup systemd -u "${USER}" --hp "${HOME}" || true
pm2 save

# ------------------------------------------------------------------------------
# 6. Install & Configure Nginx Reverse Proxy
# ------------------------------------------------------------------------------
echo "[6/7] Installing and configuring Nginx..."
sudo apt-get install -y nginx

sudo tee /etc/nginx/sites-available/n8n > /dev/null << EOF
server {
    listen 80;
    server_name ${DOMAIN};

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:${N8N_PORT};
        proxy_http_version 1.1;

        # WebSocket support (required for n8n editor)
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_buffering off;
        proxy_cache off;
        chunked_transfer_encoding off;
        proxy_read_timeout 3600s;
    }
}
EOF

sudo ln -sf /etc/nginx/sites-available/n8n /etc/nginx/sites-enabled/n8n
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl restart nginx
sudo systemctl enable nginx

# ------------------------------------------------------------------------------
# 7. Configure UFW Firewall & Issue Let's Encrypt SSL (Certbot)
# ------------------------------------------------------------------------------
if [[ "${ENABLE_UFW}" == "true" ]]; then
  echo "[7/7] Configuring UFW firewall..."
  sudo ufw allow OpenSSH
  sudo ufw allow 'Nginx Full'
  sudo ufw --force enable
fi

echo "Installing Certbot for HTTPS..."
sudo apt-get install -y certbot python3-certbot-nginx

RESOLVED_IP="$(dig +short "${DOMAIN}" | tail -n 1 || true)"
PUBLIC_IP="$(curl -fsS https://checkip.amazonaws.com 2>/dev/null || true)"

if [[ -n "${RESOLVED_IP}" && "${RESOLVED_IP}" == "${PUBLIC_IP}" ]]; then
  echo "DNS verified (${DOMAIN} -> ${PUBLIC_IP}). Issuing SSL certificate..."
  if [[ -n "${SSL_EMAIL}" ]]; then
    sudo certbot --nginx -d "${DOMAIN}" --non-interactive --agree-tos -m "${SSL_EMAIL}" --redirect
  else
    sudo certbot --nginx -d "${DOMAIN}" --redirect
  fi
  sudo certbot renew --dry-run
else
  echo "------------------------------------------------------------"
  echo " WARNING: DNS for ${DOMAIN} does not yet point to this EC2 IP."
  echo "   DNS resolves to : ${RESOLVED_IP:-<none>}"
  echo "   EC2 Public IP   : ${PUBLIC_IP:-<unknown>}"
  echo " Add an A record: n8n -> ${PUBLIC_IP:-<EC2_PUBLIC_IP>}"
  echo " Then run:"
  echo "   sudo certbot --nginx -d ${DOMAIN}"
  echo "------------------------------------------------------------"
fi

echo "============================================================"
echo " Setup complete!"
echo " Check status: pm2 status"
echo " View logs   : pm2 logs n8n"
echo " Access URL  : https://${DOMAIN}"
echo "============================================================"

