#!/bin/bash
set -e

echo "Building DataCleanup Frontend..."

npm ci
npm run build

sudo mkdir -p /var/www/datacleanup-frontend
sudo chown -R $USER:$USER /var/www/datacleanup-frontend

cp -r dist/* /var/www/datacleanup-frontend/

sudo cp deploy/nginx-frontend.conf /etc/nginx/sites-available/datacleanup-frontend
sudo ln -sf /etc/nginx/sites-available/datacleanup-frontend /etc/nginx/sites-enabled/
sudo nginx -t

echo "Frontend build complete!"
echo "Reload nginx with: sudo systemctl reload nginx"
