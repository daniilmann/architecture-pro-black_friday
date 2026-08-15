#!/usr/bin/env bash

set -euo pipefail

echo "Ожидаем готовности MongoDB..."
for attempt in {1..60}; do
  if docker compose exec -T mongodb1 mongosh --quiet \
    --eval "quit(db.adminCommand('ping').ok ? 0 : 1)" >/dev/null 2>&1; then
    break
  fi
  if [[ "$attempt" -eq 60 ]]; then
    echo "MongoDB не стала доступна за 120 секунд" >&2
    exit 1
  fi
  sleep 2
done

echo "Заполняем somedb.helloDoc тестовыми данными..."
docker compose exec -T mongodb1 mongosh --quiet <<'EOF'
db = db.getSiblingDB("somedb")
const deleteResult = db.helloDoc.deleteMany({})
const documents = []
for (let i = 0; i < 1000; i++) {
  documents.push({age: i, name: `ly${i}`})
}
const insertResult = db.helloDoc.insertMany(documents)
printjson({
  database: db.getName(),
  collection: "helloDoc",
  inserted: Object.keys(insertResult.insertedIds).length,
  documents: db.helloDoc.countDocuments({})
})
EOF

echo "Инициализация завершена. Приложение: http://localhost:8080"
