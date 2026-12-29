#!/bin/bash
set -euo pipefail
cd /opt/ai-rag-bi
if [ -f docker-compose.prod.yml ]; then
  mv -f docker-compose.prod.yml docker-compose.yml
fi
sudo docker compose build
sudo docker compose up -d
for i in $(seq 1 30); do
  if sudo docker compose exec -T api python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/v1/health/live').read()" >/dev/null 2>&1; then
    break
  fi
  sleep 4
done
sudo docker compose exec -T api alembic upgrade head
sudo docker compose ps
