#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
COMPOSE=(docker compose --project-directory "${PROJECT_DIR}" -f "${PROJECT_DIR}/compose.yaml")

wait_for_mongo() {
  local service_name="$1"
  local mongo_port="$2"
  local deadline=$((SECONDS + 120))

  until "${COMPOSE[@]}" exec -T "${service_name}" mongosh \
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
  local expected_members="$3"
  local deadline=$((SECONDS + 120))
  local check_script

  check_script="const status = db.adminCommand({replSetGetStatus: 1}); const ready = status.members.filter((member) => member.health === 1 && (member.stateStr === 'PRIMARY' || member.stateStr === 'SECONDARY')); quit(ready.length === ${expected_members} && ready.filter((member) => member.stateStr === 'PRIMARY').length === 1 ? 0 : 1);"

  until "${COMPOSE[@]}" exec -T "${service_name}" mongosh \
    --port "${mongo_port}" --quiet --eval "${check_script}" \
    >/dev/null 2>&1; do
    if (( SECONDS >= deadline )); then
      echo "Replica set on ${service_name}:${mongo_port} did not reach ${expected_members} healthy members" >&2
      return 1
    fi
    sleep 2
  done
}

"${COMPOSE[@]}" up -d \
  configsvr1 configsvr2 configsvr3 \
  shard1a shard1b shard1c \
  shard2a shard2b shard2c

for service_name in configsvr1 configsvr2 configsvr3; do
  wait_for_mongo "${service_name}" 27017
done
for service_name in shard1a shard1b shard1c; do
  wait_for_mongo "${service_name}" 27018
done
for service_name in shard2a shard2b shard2c; do
  wait_for_mongo "${service_name}" 27019
done

"${COMPOSE[@]}" exec -T configsvr1 mongosh --port 27017 --quiet <<'EOF'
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

"${COMPOSE[@]}" exec -T shard1a mongosh --port 27018 --quiet <<'EOF'
try {
  rs.initiate({
    _id: "shard1-replica-set",
    members: [
      {_id: 0, host: "shard1a:27018"},
      {_id: 1, host: "shard1b:27018"},
      {_id: 2, host: "shard1c:27018"}
    ]
  });
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
EOF

"${COMPOSE[@]}" exec -T shard2a mongosh --port 27019 --quiet <<'EOF'
try {
  rs.initiate({
    _id: "shard2-replica-set",
    members: [
      {_id: 0, host: "shard2a:27019"},
      {_id: 1, host: "shard2b:27019"},
      {_id: 2, host: "shard2c:27019"}
    ]
  });
} catch (error) {
  if (error.codeName !== "AlreadyInitialized") throw error;
}
EOF

wait_for_replica_set configsvr1 27017 3
wait_for_replica_set shard1a 27018 3
wait_for_replica_set shard2a 27019 3
"${COMPOSE[@]}" up -d mongos
wait_for_mongo mongos 27017

"${COMPOSE[@]}" exec -T mongos mongosh --port 27017 --quiet <<'EOF'
const shardNames = db.adminCommand({listShards: 1}).shards.map((shard) => shard._id);
if (!shardNames.includes("shard1")) {
  sh.addShard(
    "shard1-replica-set/shard1a:27018,shard1b:27018,shard1c:27018",
    "shard1"
  );
}
if (!shardNames.includes("shard2")) {
  sh.addShard(
    "shard2-replica-set/shard2a:27019,shard2b:27019,shard2c:27019",
    "shard2"
  );
}

sh.enableSharding("somedb");
if (!db.getSiblingDB("config").collections.findOne({_id: "somedb.helloDoc"})) {
  sh.shardCollection("somedb.helloDoc", {_id: "hashed"});
}

const appDb = db.getSiblingDB("somedb");
appDb.helloDoc.deleteMany({}, {writeConcern: {w: "majority", wtimeout: 60000}});
appDb.helloDoc.insertMany(
  Array.from({length: 1200}, (_, index) => ({
    _id: index,
    age: index,
    name: `ly${index}`
  })),
  {writeConcern: {w: "majority", wtimeout: 60000}}
);
print(`Total documents: ${appDb.helloDoc.countDocuments({})}`);
EOF

"${COMPOSE[@]}" up -d pymongo_api

for shard_spec in \
  "shard1a|mongodb://shard1a:27018,shard1b:27018,shard1c:27018/?replicaSet=shard1-replica-set" \
  "shard2a|mongodb://shard2a:27019,shard2b:27019,shard2c:27019/?replicaSet=shard2-replica-set"; do
  service_name="${shard_spec%%|*}"
  replica_set_url="${shard_spec#*|}"
  echo "${service_name} documents and replica members:"
  "${COMPOSE[@]}" exec -T "${service_name}" mongosh "${replica_set_url}" --quiet <<'EOF'
const appDb = db.getSiblingDB("somedb");
const status = db.adminCommand({replSetGetStatus: 1});
print(`Documents: ${appDb.helloDoc.countDocuments({})}`);
print(`Replica members: ${status.members.length}`);
status.members.forEach((member) => print(`  ${member.name}: ${member.stateStr}`));
EOF
done

echo "Application metrics: http://localhost:8080/helloDoc/count"
