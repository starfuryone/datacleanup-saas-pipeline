#!/bin/bash
# deploy/install.sh - Complete system installation script

set -e

echo "🚀 Installing DataCleanup SaaS Pipeline..."

# Update system
sudo apt-get update && sudo apt-get upgrade -y

# Install system dependencies
sudo apt-get install -y \
    nginx \
    redis-server \
    postgresql-13 \
    python3 \
    python3-pip \
    python3-venv \
    nodejs \
    npm \
    gcc \
    g++ \
    make \
    libmicrohttpd-dev \
    libcurl4-openssl-dev \
    libssl-dev \
    libjson-c-dev \
    certbot \
    python3-certbot-nginx

# Create application user
sudo useradd -r -s /bin/false -d /opt/datacleanup datacleanup || true

# Create directories
sudo mkdir -p /opt/datacleanup/{api,worker,frontend}
sudo chown -R $USER:$USER /opt/datacleanup

echo "✅ System dependencies installed"

# Build and install C API service
echo "🔧 Building C API Service..."
cd api_service_c
make deps
make headers
make
sudo make install
echo "✅ C API Service installed"

# Install Python worker
echo "🐍 Setting up Python Worker..."
cd ../worker_py
python3 -m venv /opt/datacleanup/worker/venv
source /opt/datacleanup/worker/venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt
cp -r app/ /opt/datacleanup/worker/
sudo cp deploy/datacleanup-worker.service /etc/systemd/system/
echo "✅ Python Worker installed"

# Build and install frontend
echo "⚛️ Building Frontend..."
cd ../dashboard-frontend
npm ci
npm run build
sudo mkdir -p /var/www/datacleanup-frontend
sudo cp -r dist/* /var/www/datacleanup-frontend/
sudo chown -R www-data:www-data /var/www/datacleanup-frontend
echo "✅ Frontend built"

# Configure services
echo "⚙️ Configuring services..."

# PostgreSQL setup
sudo -u postgres psql -c "CREATE DATABASE datacleanup;" || true
sudo -u postgres psql -c "CREATE USER datacleanup WITH PASSWORD 'secure_password';" || true
sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE datacleanup TO datacleanup;" || true

# Redis configuration
sudo systemctl enable redis-server
sudo systemctl start redis-server

# Configure nginx
sudo cp api_service_c/deploy/nginx-api.conf /etc/nginx/sites-available/datacleanup-api
sudo cp worker_py/deploy/nginx-worker.conf /etc/nginx/sites-available/datacleanup-worker
sudo cp dashboard-frontend/deploy/nginx-frontend.conf /etc/nginx/sites-available/datacleanup-frontend

sudo ln -sf /etc/nginx/sites-available/datacleanup-api /etc/nginx/sites-enabled/
sudo ln -sf /etc/nginx/sites-available/datacleanup-worker /etc/nginx/sites-enabled/
sudo ln -sf /etc/nginx/sites-available/datacleanup-frontend /etc/nginx/sites-enabled/

# Remove default nginx site
sudo rm -f /etc/nginx/sites-enabled/default

echo "✅ Services configured"

# Set permissions
sudo chown -R datacleanup:datacleanup /opt/datacleanup

# Create environment file template
cat > /opt/datacleanup/.env << 'EOF'
# DigitalOcean Spaces Configuration
DO_SPACES_KEY=your_spaces_access_key
DO_SPACES_SECRET=your_spaces_secret_key
DO_SPACES_ENDPOINT=nyc3.digitaloceanspaces.com
DO_SPACES_BUCKET=datacleanup-files
DO_SPACES_REGION=nyc3

# API Configuration
API_HOST=0.0.0.0
API_PORT=8080
JWT_SECRET=your_super_secure_jwt_secret_here
CORS_ORIGINS=https://datacleanup.pro

# Worker Configuration
WORKER_HOST=0.0.0.0
WORKER_PORT=8090
REDIS_URL=redis://localhost:6379
POSTGRES_URL=postgresql://datacleanup:secure_password@localhost/datacleanup

# AI Services
OPENAI_API_KEY=your_openai_api_key
ANTHROPIC_API_KEY=your_claude_api_key

# Email Configuration
EMAIL_PROVIDER=sendgrid
SENDGRID_API_KEY=your_sendgrid_key
SMTP_HOST=smtp.sendgrid.net
SMTP_PORT=587
SMTP_USER=apikey
SMTP_PASSWORD=your_sendgrid_key
FROM_EMAIL=noreply@datacleanup.pro

# Monitoring
LOG_LEVEL=INFO
METRICS_PORT=9090
EOF

sudo chown datacleanup:datacleanup /opt/datacleanup/.env
sudo chmod 600 /opt/datacleanup/.env

echo "📝 Environment template created at /opt/datacleanup/.env"
echo "🔧 Please edit this file with your actual API keys and configuration"

# Enable systemd services
sudo systemctl daemon-reload
sudo systemctl enable datacleanup-api
sudo systemctl enable datacleanup-worker

echo "🎉 Installation complete!"
echo ""
echo "Next steps:"
echo "1. Edit /opt/datacleanup/.env with your API keys"
echo "2. Set up SSL certificates:"
echo "   sudo certbot --nginx -d api.datacleanup.pro -d worker.datacleanup.pro -d datacleanup.pro"
echo "3. Start services:"
echo "   sudo systemctl start datacleanup-api"
echo "   sudo systemctl start datacleanup-worker"
echo "   sudo systemctl reload nginx"
echo "4. Check status:"
echo "   sudo systemctl status datacleanup-api datacleanup-worker nginx"

---

# deploy/monitoring.yml
# Docker Compose for monitoring stack
version: '3.8'

services:
  prometheus:
    image: prom/prometheus:latest
    container_name: datacleanup-prometheus
    ports:
      - "9090:9090"
    volumes:
      - ./prometheus.yml:/etc/prometheus/prometheus.yml
      - prometheus_data:/prometheus
    command:
      - '--config.file=/etc/prometheus/prometheus.yml'
      - '--storage.tsdb.path=/prometheus'
      - '--web.console.libraries=/etc/prometheus/console_libraries'
      - '--web.console.templates=/etc/prometheus/consoles'
      - '--storage.tsdb.retention.time=200h'
      - '--web.enable-lifecycle'
    networks:
      - monitoring

  grafana:
    image: grafana/grafana:latest
    container_name: datacleanup-grafana
    ports:
      - "3001:3000"
    environment:
      GF_SECURITY_ADMIN_PASSWORD: admin123
      GF_INSTALL_PLUGINS: grafana-clock-panel,grafana-simple-json-datasource
    volumes:
      - grafana_data:/var/lib/grafana
      - ./grafana/provisioning:/etc/grafana/provisioning
    networks:
      - monitoring

  redis-exporter:
    image: oliver006/redis_exporter
    container_name: datacleanup-redis-exporter
    ports:
      - "9121:9121"
    environment:
      REDIS_ADDR: "redis://host.docker.internal:6379"
    networks:
      - monitoring

  postgres-exporter:
    image: prometheuscommunity/postgres-exporter
    container_name: datacleanup-postgres-exporter
    ports:
      - "9187:9187"
    environment:
      DATA_SOURCE_NAME: "postgresql://datacleanup:secure_password@host.docker.internal/datacleanup?sslmode=disable"
    networks:
      - monitoring

volumes:
  prometheus_data:
  grafana_data:

networks:
  monitoring:
    driver: bridge

---

# deploy/prometheus.yml
global:
  scrape_interval: 15s
  evaluation_interval: 15s

rule_files:
  - "alert_rules.yml"

scrape_configs:
  - job_name: 'datacleanup-api'
    static_configs:
      - targets: ['host.docker.internal:8080']
    metrics_path: '/metrics'
    scrape_interval: 30s

  - job_name: 'datacleanup-worker'
    static_configs:
      - targets: ['host.docker.internal:8090']
    metrics_path: '/metrics'
    scrape_interval: 30s

  - job_name: 'redis'
    static_configs:
      - targets: ['redis-exporter:9121']

  - job_name: 'postgres'
    static_configs:
      - targets: ['postgres-exporter:9187']

  - job_name: 'node-exporter'
    static_configs:
      - targets: ['host.docker.internal:9100']

alerting:
  alertmanagers:
    - static_configs:
        - targets:
          - alertmanager:9093

---

# deploy/backup.sh
#!/bin/bash
# Automated backup script

set -e

BACKUP_DIR="/opt/datacleanup/backups"
DATE=$(date +%Y%m%d_%H%M%S)
RETENTION_DAYS=30

mkdir -p $BACKUP_DIR

echo "🗄️ Starting backup process..."

# Database backup
echo "📊 Backing up PostgreSQL database..."
sudo -u postgres pg_dump datacleanup > $BACKUP_DIR/db_$DATE.sql
gzip $BACKUP_DIR/db_$DATE.sql

# Configuration backup
echo "⚙️ Backing up configuration..."
cp /opt/datacleanup/.env $BACKUP_DIR/env_$DATE.backup

# Application logs
echo "📝 Backing up logs..."
journalctl -u datacleanup-api --since "24 hours ago" > $BACKUP_DIR/api_logs_$DATE.log
journalctl -u datacleanup-worker --since "24 hours ago" > $BACKUP_DIR/worker_logs_$DATE.log

# Nginx logs
cp /var/log/nginx/datacleanup-*.log $BACKUP_DIR/ 2>/dev/null || true

# Clean old backups
echo "🧹 Cleaning old backups..."
find $BACKUP_DIR -name "*.sql.gz" -type f -mtime +$RETENTION_DAYS -delete
find $BACKUP_DIR -name "*.log" -type f -mtime +$RETENTION_DAYS -delete
find $BACKUP_DIR -name "*.backup" -type f -mtime +$RETENTION_DAYS -delete

echo "✅ Backup completed: $BACKUP_DIR"

---

# deploy/health-check.sh
#!/bin/bash
# Health check script for monitoring

set -e

API_URL="https://api.datacleanup.pro/health"
WORKER_URL="https://worker.datacleanup.pro/health"
FRONTEND_URL="https://datacleanup.pro"

echo "🏥 Running health checks..."

# Check API service
echo "🔍 Checking API service..."
if curl -sf $API_URL > /dev/null; then
    echo "✅ API service: healthy"
else
    echo "❌ API service: unhealthy"
    exit 1
fi

# Check Worker service
echo "🔍 Checking Worker service..."
if curl -sf $WORKER_URL > /dev/null; then
    echo "✅ Worker service: healthy"
else
    echo "❌ Worker service: unhealthy"
    exit 1
fi

# Check Frontend
echo "🔍 Checking Frontend..."
if curl -sf $FRONTEND_URL > /dev/null; then
    echo "✅ Frontend: healthy"
else
    echo "❌ Frontend: unhealthy"
    exit 1
fi

# Check Redis
echo "🔍 Checking Redis..."
if redis-cli ping | grep -q PONG; then
    echo "✅ Redis: healthy"
else
    echo "❌ Redis: unhealthy"
    exit 1
fi

# Check PostgreSQL
echo "🔍 Checking PostgreSQL..."
if sudo -u postgres psql -c "SELECT 1;" datacleanup > /dev/null 2>&1; then
    echo "✅ PostgreSQL: healthy"
else
    echo "❌ PostgreSQL: unhealthy"
    exit 1
fi

echo "🎉 All services healthy!"

---

# deploy/ssl-setup.sh
#!/bin/bash
# SSL certificate setup with Let's Encrypt

set -e

DOMAINS="api.datacleanup.pro worker.datacleanup.pro datacleanup.pro"
EMAIL="admin@datacleanup.pro"

echo "🔒 Setting up SSL certificates..."

# Install certbot
sudo apt-get update
sudo apt-get install -y certbot python3-certbot-nginx

# Stop nginx temporarily
sudo systemctl stop nginx

# Get certificates
for domain in $DOMAINS; do
    echo "📜 Getting certificate for $domain..."
    sudo certbot certonly --standalone -d $domain --email $EMAIL --agree-tos --non-interactive
done

# Start nginx
sudo systemctl start nginx

# Test nginx configuration
sudo nginx -t

# Set up auto-renewal
echo "⏰ Setting up auto-renewal..."
sudo systemctl enable certbot.timer
sudo systemctl start certbot.timer

# Test renewal
sudo certbot renew --dry-run

echo "✅ SSL certificates installed and auto-renewal configured"
echo "📋 Certificate locations:"
for domain in $DOMAINS; do
    echo "  $domain: /etc/letsencrypt/live/$domain/"
done

---

# deploy/update.sh
#!/bin/bash
# Update script for rolling deployments

set -e

echo "🔄 Starting DataCleanup update..."

# Backup current state
./backup.sh

# Update API service
echo "🔧 Updating API service..."
cd ../api_service_c
make clean
make
sudo systemctl stop datacleanup-api
sudo make install
sudo systemctl start datacleanup-api

# Update Worker service
echo "🐍 Updating Worker service..."
cd ../worker_py
source /opt/datacleanup/worker/venv/bin/activate
pip install -r requirements.txt --upgrade
sudo systemctl restart datacleanup-worker

# Update Frontend
echo "⚛️ Updating Frontend..."
cd ../dashboard-frontend
npm ci
npm run build
sudo cp -r dist/* /var/www/datacleanup-frontend/
sudo systemctl reload nginx

# Health check
echo "🏥 Running health checks..."
sleep 10
./health-check.sh

echo "✅ Update completed successfully!"

---

# Makefile (root level)
.PHONY: install build deploy clean test health backup

install:
	@echo "🚀 Installing DataCleanup SaaS Pipeline..."
	@chmod +x deploy/install.sh
	@./deploy/install.sh

build:
	@echo "🔨 Building all components..."
	@cd api_service_c && make
	@cd worker_py && pip install -r requirements.txt
	@cd dashboard-frontend && npm ci && npm run build

deploy:
	@echo "🚀 Deploying to production..."
	@chmod +x deploy/update.sh
	@./deploy/update.sh

clean:
	@echo "🧹 Cleaning build artifacts..."
	@cd api_service_c && make clean
	@cd dashboard-frontend && rm -rf dist node_modules
	@cd worker_py && rm -rf __pycache__ *.egg-info

test:
	@echo "🧪 Running tests..."
	@cd api_service_c && make test
	@cd worker_py && python -m pytest
	@cd dashboard-frontend && npm test

health:
	@echo "🏥 Running health checks..."
	@chmod +x deploy/health-check.sh
	@./deploy/health-check.sh

backup:
	@echo "🗄️ Creating backup..."
	@chmod +x deploy/backup.sh
	@./deploy/backup.sh

ssl:
	@echo "🔒 Setting up SSL..."
	@chmod +x deploy/ssl-setup.sh
	@sudo ./deploy/ssl-setup.sh

monitoring:
	@echo "📊 Starting monitoring stack..."
	@cd deploy && docker-compose -f monitoring.yml up -d

logs-api:
	@sudo journalctl -u datacleanup-api -f

logs-worker:
	@sudo journalctl -u datacleanup-worker -f

logs-nginx:
	@sudo tail -f /var/log/nginx/datacleanup-*.log

status:
	@echo "📊 Service Status:"
	@sudo systemctl status datacleanup-api datacleanup-worker nginx redis postgresql || true
