# api_service_c/Makefile
CC = gcc
CFLAGS = -Wall -Wextra -O2 -std=c99
LIBS = -lmicrohttpd -lcurl -lssl -lcrypto -ljson-c
SRCDIR = src
INCDIR = include
OBJDIR = obj
TARGET = datacleanup-api

SOURCES = $(wildcard $(SRCDIR)/*.c)
OBJECTS = $(SOURCES:$(SRCDIR)/%.c=$(OBJDIR)/%.o)

.PHONY: all clean install

all: $(TARGET)

$(TARGET): $(OBJECTS)
	$(CC) $(OBJECTS) $(LIBS) -o $@

$(OBJDIR)/%.o: $(SRCDIR)/%.c | $(OBJDIR)
	$(CC) $(CFLAGS) -I$(INCDIR) -c $< -o $@

$(OBJDIR):
	mkdir -p $(OBJDIR)

clean:
	rm -rf $(OBJDIR) $(TARGET)

install: $(TARGET)
	sudo cp $(TARGET) /usr/local/bin/
	sudo cp deploy/datacleanup-api.service /etc/systemd/system/
	sudo systemctl daemon-reload
	sudo systemctl enable datacleanup-api

deps:
	sudo apt-get update
	sudo apt-get install -y libmicrohttpd-dev libcurl4-openssl-dev libssl-dev libjson-c-dev

# Development targets
dev: CFLAGS += -g -DDEBUG
dev: $(TARGET)

test:
	./$(TARGET) &
	sleep 2
	curl -s http://localhost:8080/health
	pkill $(TARGET)

# Header files content
headers:
	@echo "Creating header files..."
	@mkdir -p $(INCDIR)
	@cat > $(INCDIR)/config.h << 'EOF'
#ifndef CONFIG_H
#define CONFIG_H

#include <stdlib.h>

typedef struct {
    char *spaces_key;
    char *spaces_secret;
    char *spaces_endpoint;
    char *spaces_bucket;
    char *spaces_region;
    char *jwt_secret;
    int port;
} APIConfig;

int load_config(APIConfig *config);
void free_config(APIConfig *config);

#endif
EOF
	@cat > $(INCDIR)/auth.h << 'EOF'
#ifndef AUTH_H
#define AUTH_H

int validate_jwt_token(const char *token, const char *secret);
char* generate_jwt_token(const char *user_id, const char *secret, int expires);

#endif
EOF
	@cat > $(INCDIR)/spaces.h << 'EOF'
#ifndef SPACES_H
#define SPACES_H

char* generate_presigned_url(const char *method, const char *key, 
                           const char *access_key, const char *secret_key,
                           const char *endpoint, const char *bucket, 
                           int expires);
int upload_to_spaces(const char *local_path, const char *key);
int download_from_spaces(const char *key, const char *local_path);

#endif
EOF

# api_service_c/deploy/datacleanup-api.service
systemd:
	@mkdir -p deploy
	@cat > deploy/datacleanup-api.service << 'EOF'
[Unit]
Description=DataCleanup API Service
After=network.target
Wants=network.target

[Service]
Type=simple
User=datacleanup
Group=datacleanup
WorkingDirectory=/opt/datacleanup/api
ExecStart=/usr/local/bin/datacleanup-api
Restart=always
RestartSec=5
Environment=PATH=/usr/local/bin:/usr/bin:/bin
EnvironmentFile=/opt/datacleanup/.env

# Security settings
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/opt/datacleanup
CapabilityBoundingSet=CAP_NET_BIND_SERVICE

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=datacleanup-api

[Install]
WantedBy=multi-user.target
EOF

# Nginx configuration
nginx:
	@mkdir -p deploy
	@cat > deploy/nginx-api.conf << 'EOF'
server {
    listen 80;
    server_name api.datacleanup.pro;

    # Redirect to HTTPS
    return 301 https://$server_name$request_uri;
}

server {
    listen 443 ssl http2;
    server_name api.datacleanup.pro;

    # SSL configuration
    ssl_certificate /etc/letsencrypt/live/api.datacleanup.pro/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/api.datacleanup.pro/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-RSA-AES256-GCM-SHA512:DHE-RSA-AES256-GCM-SHA512;
    ssl_prefer_server_ciphers off;

    # Security headers
    add_header X-Frame-Options DENY;
    add_header X-Content-Type-Options nosniff;
    add_header X-XSS-Protection "1; mode=block";
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains";

    # CORS headers for API
    add_header Access-Control-Allow-Origin "*" always;
    add_header Access-Control-Allow-Methods "GET, POST, OPTIONS" always;
    add_header Access-Control-Allow-Headers "Authorization, Content-Type" always;

    # Handle preflight requests
    if ($request_method = 'OPTIONS') {
        add_header Access-Control-Max-Age 86400;
        add_header Content-Length 0;
        return 204;
    }

    # Proxy to API service
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        
        # Timeouts
        proxy_connect_timeout 5s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;
    }

    # Health check endpoint
    location /health {
        proxy_pass http://127.0.0.1:8080/health;
        access_log off;
    }

    # Rate limiting
    limit_req_zone $binary_remote_addr zone=api:10m rate=10r/s;
    limit_req zone=api burst=20 nodelay;

    # Logging
    access_log /var/log/nginx/datacleanup-api.access.log;
    error_log /var/log/nginx/datacleanup-api.error.log;
}
EOF

setup: deps headers systemd nginx
	@echo "C API service setup complete!"
	@echo "Run 'make' to build, 'make install' to deploy"
