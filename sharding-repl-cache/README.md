# MongoDB sharding with replication and Redis cache

Проект поднимает шардированный кластер MongoDB, Redis и приложение FastAPI. В кластере
есть два шарда, и каждый шард является replica set из трёх узлов:

- `shard1-replica-set`: `shard1a`, `shard1b`, `shard1c`;
- `shard2-replica-set`: `shard2a`, `shard2b`, `shard2c`.

В каждом наборе MongoDB выбирает один `PRIMARY`, два остальных узла становятся
`SECONDARY`. Метаданные шардирования хранятся в отдельном replica set из трёх
config server. Приложение подключается к кластеру через `mongos`, а результаты
эндпоинта `/{collection_name}/users` кеширует в Redis на 60 секунд.

## Автоматическая настройка

Все команды можно запускать из директории `sharding-repl-cache`. Для первого
запуска достаточно выполнить:

```shell
chmod +x scripts/mongo-init.sh
./scripts/mongo-init.sh
```

Скрипт выполняет всю настройку в правильном порядке:

1. запускает контейнеры и ожидает готовности всех узлов MongoDB;
2. создаёт replica set config server;
3. создаёт replica set из трёх узлов для каждого шарда;
4. ждёт выбора `PRIMARY` и перехода двух реплик в состояние `SECONDARY`;
5. регистрирует оба replica set как шарды в `mongos`;
6. включает шардирование `somedb.helloDoc` по хешу `_id`;
7. создаёт 1200 документов с `writeConcern: majority`;
8. выводит количество документов и участников replica set для обоих шардов.

Redis запускается автоматически как зависимость приложения. Приложение получает
адрес кеша из переменной `REDIS_URL=redis://redis:6379`.

Скрипт можно запускать повторно. Replica set и шарды повторно не создаются, а
тестовые документы пересоздаются.

## Ручная настройка репликации

Ниже приведены команды, которые автоматизированы в `scripts/mongo-init.sh`. Они
также подходят для пошаговой проверки настройки.

Сначала запустите все сервисы:

```shell
docker compose up -d
```

### 1. Replica set для config server

Подключитесь к первому config server и добавьте все три узла:

```shell
docker compose exec -T configsvr1 mongosh --port 27017 --quiet <<'EOF'
rs.initiate({
  _id: "config-server-replica-set",
  configsvr: true,
  members: [
    {_id: 0, host: "configsvr1:27017"},
    {_id: 1, host: "configsvr2:27017"},
    {_id: 2, host: "configsvr3:27017"}
  ]
})
EOF
```

### 2. Репликация первого шарда

Все участники первого набора используют имя `shard1-replica-set` и порт 27018:

```shell
docker compose exec -T shard1a mongosh --port 27018 --quiet <<'EOF'
rs.initiate({
  _id: "shard1-replica-set",
  members: [
    {_id: 0, host: "shard1a:27018"},
    {_id: 1, host: "shard1b:27018"},
    {_id: 2, host: "shard1c:27018"}
  ]
})
EOF
```

### 3. Репликация второго шарда

Все участники второго набора используют имя `shard2-replica-set` и порт 27019:

```shell
docker compose exec -T shard2a mongosh --port 27019 --quiet <<'EOF'
rs.initiate({
  _id: "shard2-replica-set",
  members: [
    {_id: 0, host: "shard2a:27019"},
    {_id: 1, host: "shard2b:27019"},
    {_id: 2, host: "shard2c:27019"}
  ]
})
EOF
```

Дождитесь, пока в каждом наборе появится один `PRIMARY` и два `SECONDARY`.
Проверить состояния можно командами:

```shell
docker compose exec -T shard1a mongosh --port 27018 --quiet \
  --eval 'rs.status().members.map(({name, stateStr}) => ({name, stateStr}))'

docker compose exec -T shard2a mongosh --port 27019 --quiet \
  --eval 'rs.status().members.map(({name, stateStr}) => ({name, stateStr}))'
```

### 4. Подключение replica set как шардов

Когда все три replica set готовы, зарегистрируйте оба шарда через `mongos`:

```shell
docker compose exec -T mongos mongosh --port 27017 --quiet <<'EOF'
sh.addShard(
  "shard1-replica-set/shard1a:27018,shard1b:27018,shard1c:27018",
  "shard1"
)
sh.addShard(
  "shard2-replica-set/shard2a:27019,shard2b:27019,shard2c:27019",
  "shard2"
)
sh.enableSharding("somedb")
sh.shardCollection("somedb.helloDoc", {_id: "hashed"})
EOF
```

После этого можно добавить тестовые данные командой из скрипта или повторно
запустить `./scripts/mongo-init.sh`: уже созданные replica set и шарды будут
распознаны автоматически.

## Проверка результата

Проверьте общее количество документов через приложение:

```shell
curl --fail --silent http://localhost:8080/helloDoc/count
```

Ожидаемые ключевые значения ответа:

```json
{
  "status": "OK",
  "mongo_db": "somedb",
  "items_count": 1200
}
```

Корневой эндпоинт <http://localhost:8080/> показывает топологию
`Sharded`, подключение через `mongos`, список шардов и `cache_enabled: true`.
Состав replica set и распределение документов проверяются командами `mongosh` ниже.
Swagger UI — на <http://localhost:8080/docs>.

### Проверка кеширования

Первый запрос к списку пользователей намеренно выполняется около одной секунды.
Его результат записывается в Redis, поэтому повторные запросы в течение 60 секунд
должны выполняться менее чем за 100 мс:

```shell
curl --silent --output /dev/null \
  --write-out 'first request: %{time_total}s\n' \
  http://localhost:8080/helloDoc/users

curl --silent --output /dev/null \
  --write-out 'cached request: %{time_total}s\n' \
  http://localhost:8080/helloDoc/users
```

Проверить доступность Redis и наличие кешированного значения можно командами:

```shell
docker compose exec -T redis redis-cli ping
docker compose exec -T redis redis-cli dbsize
```

Корневой эндпоинт также показывает состояние кеша: поле `cache_enabled` в ответе
`http://localhost:8080/` должно иметь значение `true`.

Дополнительно количество документов можно проверить через полную строку
подключения каждого replica set. Драйвер сам найдёт текущий `PRIMARY`, даже если
после перевыборов им стал не первый узел:

```shell
docker compose exec -T shard1a mongosh \
  'mongodb://shard1a:27018,shard1b:27018,shard1c:27018/?replicaSet=shard1-replica-set' \
  --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'

docker compose exec -T shard2a mongosh \
  'mongodb://shard2a:27019,shard2b:27019,shard2c:27019/?replicaSet=shard2-replica-set' \
  --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'
```

## Остановка

Остановить контейнеры с сохранением данных:

```shell
docker compose down
```

Полностью удалить контейнеры и данные кластера перед чистой повторной
инициализацией:

```shell
docker compose down --volumes
```
