# DataCleanup SaaS Pipeline

A production-ready hybrid C/Python data cleaning pipeline with React dashboard.

## Architecture
- **Droplet A**: C API service (presigned URLs, auth)
- **Droplet B**: Python worker (AI cleaning, processing)
- **Frontend**: React dashboard with charts and analytics

## Quick Start
```bash
# 1. Configure environment
cp .env.example .env
# Edit .env with your keys

# 2. Build C API service
cd api_service_c && make

# 3. Setup Python worker
cd worker_py && pip install -r requirements.txt

# 4. Build frontend
cd dashboard-frontend && npm install && npm run build

# 5. Deploy with systemd + nginx
sudo cp deploy/*.service /etc/systemd/system/
sudo systemctl enable --now datacleanup-api datacleanup-worker
```

## Features
- 🔒 Secure presigned URLs (C service)
- 🤖 AI-powered data cleaning & deduplication
- 📊 Real-time processing analytics
- 📧 Email notifications with results
- 🚀 Production-ready deployment
