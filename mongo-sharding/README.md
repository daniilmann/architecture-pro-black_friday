# MongoDB sharding

Проект запускает приложение FastAPI и шардированный кластер MongoDB из двух
шардов. Метаданные кластера хранятся в replica set из трёх config server,
а приложение обращается к данным через `mongos`.

## Запуск и инициализация

Все команды ниже нужно выполнять из директории `mongo-sharding`.

1. Сделайте скрипт инициализации исполняемым:

   ```shell
   chmod +x scripts/mongo-init.sh
   ```

2. Запустите контейнеры, создайте replica set, подключите шарды, включите
   шардирование коллекции `somedb.helloDoc` и добавьте 1200 документов:

   ```shell
   ./scripts/mongo-init.sh
   ```

Скрипт можно запускать повторно: конфигурация replica set и шарды не создаются
заново, а тестовые документы пересоздаются.

## Проверка

Общее количество документов через `mongos`:

```shell
docker compose exec -T mongos mongosh --port 27017 --quiet <<'EOF'
db = db.getSiblingDB("somedb")
db.helloDoc.countDocuments({})
EOF
```

Количество документов непосредственно на первом шарде:

```shell
docker compose exec -T shard1 mongosh --port 27018 --quiet <<'EOF'
db = db.getSiblingDB("somedb")
db.helloDoc.countDocuments({})
EOF
```

Количество документов непосредственно на втором шарде:

```shell
docker compose exec -T shard2 mongosh --port 27019 --quiet <<'EOF'
db = db.getSiblingDB("somedb")
db.helloDoc.countDocuments({})
EOF
```

Сумма результатов на `shard1` и `shard2` должна совпасть с общим количеством
через `mongos` и быть не меньше 1000.

Приложение доступно по адресу <http://localhost:8080>. Корневой эндпоинт
показывает топологию `Sharded`, подключение через `mongos`, список шардов
и общее количество документов. Распределение по шардам проверяется приведёнными
выше командами `mongosh`. Swagger UI находится по адресу <http://localhost:8080/docs>.

## Остановка

Остановить контейнеры с сохранением данных:

```shell
docker compose down
```

Остановить контейнеры и удалить данные кластера:

```shell
docker compose down --volumes
```
