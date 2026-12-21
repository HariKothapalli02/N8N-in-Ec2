# Hosting n8n on AWS EC2 with Node.js, PM2, and Nginx

> **Assumptions:** Ubuntu 22.04 / 24.04 LTS on AWS EC2.
> **Domain:** `n8n.harikothapalli.space` (replace `<EC2_PUBLIC_IP>` with your EC2 instance's Elastic/Public IPv4 address).

---

## 0. Domain DNS & AWS EC2 Security Group

### A. Point Your Domain to EC2 (DNS Record)

In your domain registrar / DNS provider for `harikothapalli.space` (e.g., Hostinger, Namecheap, GoDaddy, Cloudflare, or Route 53), add an **A record**:

| Type | Name / Host | Value / Points To | TTL  |
| ---- | ----------- | ----------------- | ---- |
| A    | `n8n`       | `<EC2_PUBLIC_IP>` | Auto / 300 |

> **Tip:** Allocate an **Elastic IP** in AWS EC2 and associate it with your instance so the IP doesn't change if the instance restarts. If using Cloudflare, set Proxy status to **DNS only (grey cloud)** while running Certbot.

Verify DNS propagation before running Certbot:

```bash
dig +short n8n.harikothapalli.space
# or on Windows:
# nslookup n8n.harikothapalli.space
```

### B. AWS EC2 Security Group (Inbound Rules)

Before running commands, open these ports in your EC2 Security Group:

| Type  | Port | Source        | Purpose                  |
| ----- | ---- | ------------- | ------------------------ |
| SSH   | 22   | Your IP       | Server access            |
| HTTP  | 80   | 0.0.0.0/0     | Nginx / Certbot          |
| HTTPS | 443  | 0.0.0.0/0     | Nginx (SSL)              |

> Keep port `5678` closed publicly—Nginx will reverse-proxy traffic to `127.0.0.1:5678`.

---

## 1. Connect to EC2 & Update the System

```bash
ssh -i /path/to/your-key.pem ubuntu@<EC2_PUBLIC_IP>

sudo apt update && sudo apt upgrade -y
sudo apt install -y curl build-essential
```

*(Optional — recommended on small instances like `t2.micro`/`t3.micro` with 1 GB RAM: add 2 GB swap so npm/n8n don't run out of memory)*

```bash
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

---

## 2. Install Node.js (v22 LTS)

```bash
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt install -y nodejs

# Verify installation
node -v
npm -v
```

---

## 3. Install n8n and PM2 Globally

```bash
sudo npm install -g n8n pm2

# Verify installation
n8n --version
pm2 -v
```

---

## 4. Configure & Start n8n with PM2

Create a PM2 ecosystem file so environment variables are persisted cleanly:

```bash
mkdir -p ~/n8n-config
cat << 'EOF' > ~/n8n-config/ecosystem.config.js
module.exports = {
  apps: [
    {
      name: "n8n",
      script: "n8n",
      args: "start",
      env: {
        N8N_HOST: "n8n.harikothapalli.space",
        N8N_PORT: 5678,
        N8N_PROTOCOL: "https",
        WEBHOOK_URL: "https://n8n.harikothapalli.space/",
        N8N_PROXY_HOPS: 1,
        GENERIC_TIMEZONE: "UTC",
        // If accessing via HTTP (no SSL yet), set N8N_PROTOCOL to "http",
        // WEBHOOK_URL to "http://<EC2_PUBLIC_IP>/", and uncomment below:
        // N8N_SECURE_COOKIE: "false",
      },
    },
  ],
};
EOF
```

Start n8n with PM2 and enable auto-start on reboot:

```bash
pm2 start ~/n8n-config/ecosystem.config.js
pm2 save
pm2 startup
```

> **Important:** `pm2 startup` will print a `sudo env PATH=...` command. Copy and run that exact command, then run `pm2 save` again.

Check that n8n is running:

```bash
pm2 status
pm2 logs n8n --lines 30
```

---

## 5. Install & Configure Nginx as a Reverse Proxy

```bash
sudo apt install -y nginx
```

Create the Nginx site configuration (includes WebSocket support required by the n8n editor):

```bash
sudo tee /etc/nginx/sites-available/n8n > /dev/null << 'EOF'
server {
    listen 80;
    server_name n8n.harikothapalli.space;

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:5678;
        proxy_http_version 1.1;

        # WebSocket support (required for n8n UI)
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        proxy_buffering off;
        proxy_cache off;
        chunked_transfer_encoding off;
        proxy_read_timeout 3600s;
    }
}
EOF
```

Enable the site, test the config, and reload Nginx:

```bash
sudo ln -s /etc/nginx/sites-available/n8n /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl restart nginx
sudo systemctl enable nginx
```

---

## 6. Enable HTTPS with Let's Encrypt (Certbot)

*(Requires a domain name with an `A` record pointing to your EC2 Public IP)*

```bash
sudo apt install -y certbot python3-certbot-nginx
sudo certbot --nginx -d n8n.harikothapalli.space
```

Verify automatic renewal:

```bash
sudo certbot renew --dry-run
```

---

## 7. (Optional) Configure UFW Firewall

```bash
sudo ufw allow OpenSSH
sudo ufw allow 'Nginx Full'
sudo ufw enable
sudo ufw status
```

---

## 8. Useful Day-2 Management Commands

```bash
# Check status and logs
pm2 status
pm2 logs n8n

# Restart after editing ecosystem.config.js
pm2 restart ~/n8n-config/ecosystem.config.js --update-env
pm2 save

# Update n8n to the latest version
sudo npm install -g n8n@latest
pm2 restart n8n

# Check Nginx logs if something fails
sudo tail -f /var/log/nginx/error.log
```

