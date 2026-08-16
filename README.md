# MongoDB sharding, replication and Redis cache

Финальный стенд находится в директории `sharding-repl-cache` и включает:

- два MongoDB-шарда, каждый в виде replica set из трёх узлов;
- replica set из трёх config server и маршрутизатор `mongos`;
- Redis для кеширования;
- FastAPI-приложение из обязательного образа `kazhem/pymongo_api:1.0.0`.

## Запуск

Требуется установленный и запущенный Docker. Из корня проекта выполните:

```shell
cd sharding-repl-cache
./scripts/mongo-init.sh
```

Скрипт сам запустит Docker Compose, создаст replica set, подключит шарды,
включит шардирование `somedb.helloDoc` и добавит 1200 тестовых документов.
Его можно безопасно запускать повторно.

## Проверка

Убедитесь, что все сервисы имеют состояние `Up`:

```shell
docker compose ps
```

Проверьте JSON приложения:

```shell
curl --fail --silent http://localhost:8080/
```

В ответе должны присутствовать:

- `"mongo_topology_type":"Sharded"`;
- `"mongo_is_mongos":true`;
- два шарда в поле `shards`;
- коллекция `helloDoc` с 1200 документами;
- `"cache_enabled":true` и `"status":"OK"`.

В браузере откройте <http://localhost:8080/>. Swagger UI доступен по адресу
<http://localhost:8080/docs>.

Если проект запущен на удалённой виртуальной машине, вместо `localhost`
используйте её публичный IP-адрес. Узнать его можно командой:

```shell
curl --silent http://ifconfig.me
```

## Остановка

Команды выполняются из директории `sharding-repl-cache`.

Остановить сервисы с сохранением данных:

```shell
docker compose down
```

Остановить сервисы и удалить данные MongoDB и Redis:

```shell
docker compose down --volumes
```
