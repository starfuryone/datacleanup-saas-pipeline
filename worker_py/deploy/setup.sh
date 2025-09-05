#!/bin/bash
set -e

echo "Setting up DataCleanup Python Worker..."

sudo mkdir -p /opt/datacleanup/worker
sudo chown -R $USER:$USER /opt/datacleanup

cp -r app/ /opt/datacleanup/worker/
cp requirements.txt /opt/datacleanup/worker/

cd /opt/datacleanup/worker
python3 -m venv venv
source venv/bin/activate

pip install --upgrade pip
pip install -r requirements.txt

sudo useradd -r -s /bin/false -d /opt/datacleanup datacleanup || true
sudo chown -R datacleanup:datacleanup /opt/datacleanup

sudo cp deploy/datacleanup-worker.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable datacleanup-worker

sudo cp deploy/nginx-worker.conf /etc/nginx/sites-available/datacleanup-worker
sudo ln -sf /etc/nginx/sites-available/datacleanup-worker /etc/nginx/sites-enabled/
sudo nginx -t

echo "Worker setup complete!"
