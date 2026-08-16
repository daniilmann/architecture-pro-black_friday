#!/usr/bin/env bash

set -euo pipefail

wait_for_mongo() {
  local service_name="$1"
  local mongo_port="$2"
  local deadline=$((SECONDS + 120))

  until docker compose exec -T "${service_name}" mongosh \
    --port "${mongo_port}" --quiet --eval 'db.adminCommand({ping: 1})' \
    >/dev/null 2>&1; do
    if (( SECONDS >= deadline )); then
      echo "MongoDB service ${service_name}:${mongo_port} did not become ready" >&2
      return 1
    fi
    sleep 2
  done
}

wait_for_replica_set() {
  local service_name="$1"
  local mongo_port="$2"
  local deadline=$((SECONDS + 120))

  until docker compose exec -T "${service_name}" mongosh \
    --port "${mongo_port}" --quiet \
    --eval 'quit(db.hello().primary ? 0 : 1)' \
    >/dev/null 2>&1; do
    if (( SECONDS >= deadline )); then
      echo "Replica set on ${service_name}:${mongo_port} has no elected primary" >&2
      return 1
    fi
    sleep 2
  done
}

docker compose up -d

wait_for_mongo configsvr1 27017
wait_for_mongo configsvr2 27017
wait_for_mongo configsvr3 27017
wait_for_mongo shard1 27018
wait_for_mongo shard2 27019

docker compose exec -T configsvr1 mongosh --port 27017 --quiet <<'EOF'
try {
  rs.initiate({
    _id: "config-server-replica-set",
    configsvr: true,
    members: [
      {_id: 0, host: "configsvr1:27017"},
      {_id: 1, host: "configsvr2:27017"},
      {_id: 2, host: "configsvr3:27017"}
    ]
  });
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
EOF

docker compose exec -T shard1 mongosh --port 27018 --quiet <<'EOF'
try {
  rs.initiate({
    _id: "shard1-replica-set",
    members: [{_id: 0, host: "shard1:27018"}]
  });
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
EOF

docker compose exec -T shard2 mongosh --port 27019 --quiet <<'EOF'
try {
  rs.initiate({
    _id: "shard2-replica-set",
    members: [{_id: 0, host: "shard2:27019"}]
  });
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
EOF

wait_for_replica_set configsvr1 27017
wait_for_replica_set shard1 27018
wait_for_replica_set shard2 27019
wait_for_mongo mongos 27017

docker compose exec -T mongos mongosh --port 27017 --quiet <<'EOF'
const shardNames = db.adminCommand({listShards: 1}).shards.map((shard) => shard._id);
if (!shardNames.includes("shard1")) {
  sh.addShard("shard1-replica-set/shard1:27018", "shard1");
}
if (!shardNames.includes("shard2")) {
  sh.addShard("shard2-replica-set/shard2:27019", "shard2");
}

try {
  sh.enableSharding("somedb");
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
if (!db.getSiblingDB("config").collections.findOne({_id: "somedb.helloDoc"})) {
  sh.shardCollection("somedb.helloDoc", {_id: "hashed"});
}

const appDb = db.getSiblingDB("somedb");
appDb.helloDoc.deleteMany({});
appDb.helloDoc.insertMany(
  Array.from({length: 1200}, (_, index) => ({
    _id: index,
    age: index,
    name: `ly${index}`
  }))
);
print(`Total documents: ${appDb.helloDoc.countDocuments({})}`);
EOF

echo "Documents on shard1:"
docker compose exec -T shard1 mongosh --port 27018 --quiet <<'EOF'
db = db.getSiblingDB("somedb");
print(db.helloDoc.countDocuments({}));
EOF

echo "Documents on shard2:"
docker compose exec -T shard2 mongosh --port 27019 --quiet <<'EOF'
db = db.getSiblingDB("somedb");
print(db.helloDoc.countDocuments({}));
EOF
