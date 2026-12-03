# Lab 5 – presentation guide (step by step, per grade)

Team 6, *In Kahoots with the Undead*, Lab 5 "Sharding and Replication" (5.0.0).

- **Postman:** import `postman/lab5-sharding-replication.postman_collection.json` and the environment `deploy/lab5.postman_environment.json`. The URLs are written in full (localhost), no environment needed: open the collection → **Variables** tab → set `adminKey` = the `ADMIN_KEY` line of `deploy/.env` → Save.
- **Folders = grades (Grade 1 … Grade 10; no Grade 8 folder: 2PC was replaced by sagas).** Click the numbered steps **one by one, top to bottom** (each one saves ids in the environment for the next). The **Tests** tab under each response shows the green checks; the **Console** (bottom left) shows the explanation lines.
- **Terminal** steps are PowerShell, run from the repository root. Define this once per terminal:

```powershell
function dc { docker compose -f deploy/docker-compose.yml --env-file deploy/.env @args }
```

---

## Before the presentation (15 minutes before)

1. **Get the code** (first time only):
   ```powershell
   git clone --recurse-submodules https://github.com/kahoots-undead-faf-team-6/kahoots-with-the-undead.git
   cd kahoots-with-the-undead
   git checkout development
   git submodule update --init
   ```
2. **Secrets** (first time only, in Git Bash): `bash deploy/setup-env.sh` → writes `deploy/.env`. Do **not** use `--demo` (its low limits give 429s in the middle of the demo).
3. **ETL image.** If `gabriel120405/etl-service:5.0.0` is not on DockerHub yet, build it locally once with the same name, so compose uses it:
   ```powershell
   docker build -t gabriel120405/etl-service:5.0.0 services/etl-service
   ```
4. **Start everything** (with Grafana and Prometheus):
   ```powershell
   dc --profile monitoring pull --ignore-pull-failures
   dc --profile monitoring up -d
   dc ps            # wait ~1-2 minutes until everything is "healthy"
   ```
5. **Warm-up run:** Postman → right-click the collection → **Run** → select only **Grade 1** and **Grade 10**, run. All green = ready. Then run **Grade 1** once by hand (it creates the player you use in the demo).
6. Open in the browser, each in its own tab:
   - README on GitHub: `https://github.com/kahoots-undead-faf-team-6/kahoots-with-the-undead/tree/development#3-architecture-diagram`
   - Grafana: `http://localhost:3000` (dashboards **Kahoots Analytics** and **Message Broker**)
   - `docs/lab5/consistent-hashing.md` on GitHub

---

## One-click check before the presentation

`run-lab5.ps1` (next to the collection) starts the stack, waits until every container is healthy, runs every folder with Newman, stops the database primary and `cache-2` between the before/after steps, and writes `results/summary.txt`.

## Grade 1 – Exist

Show the stack running: `dc ps` (about 45 containers, all healthy) and Postman **Grade 1 → 5. Service Discovery: every service registered** (green checks for all 9 services).

## Grade 2 – Forgotten components on the diagram

**Where:** README §3 "Architecture Diagram" (GitHub tab).
**Say:** components that ran since Labs 2–4 but were not drawn are now on it: `logs-init` (shared logs volume), the `db-scripts` seeds, the Service Discovery alerts (Telegram/Discord), the WebSocket negotiation (`/ws/negotiate`). Point at them in the diagram and its legend; the table "Lab 5 at a glance" lists them.

## Grade 3 – Data Warehouse, ETL, Cache on the diagram

**Where:** same diagram.
**Point at:** the **Cache** box (Valkey ×3, sharded by the gateway's ring), **etl-service** reading the replicas (`:5433`, Mongo `secondaryPreferred`) → **dw-db** → Grafana Analytics, every database as 3 nodes behind a pg-router, and the saga coordinator inside the Message Broker (saga diagram under it).

## Grade 4 – Data Warehouse + ETL

**Postman:** folder **Grade 4**
1. **ETL /status** → every source and `dw-db` in `dependencies` (Console shows them).
2. **Run the ETL now** → `status: SUCCESS`, `rowsLoaded` per fact table (Console).
3. **ETL run history** → the scheduled runs (every 5 min) and yours.

**Terminal** (show the warehouse itself):
```powershell
dc exec dw-db psql -U dw -d dw -c "\dt dw.*"
dc exec dw-db psql -U dw -d dw -c "SELECT 'game sessions', count(*) FROM dw.fact_game_session UNION ALL SELECT 'exam attempts', count(*) FROM dw.fact_exam_attempt UNION ALL SELECT 'base upgrades', count(*) FROM dw.fact_base_upgrade"
```
**Browser:** Grafana → **Kahoots Analytics**.
**Say:** star schema (`dim_*` + `fact_*`), incremental by watermark (`etl_watermarks`), upsert by `source_id`, reads only the replicas so it never loads the primaries, never writes to a source.

## Grade 5 – Replication + failover (min. 2 replicas)

**Postman:** folder **Grade 5**
1. The four **…-db: one primary, two standbys, no lag** requests (ports 8008–8011): 1 primary + 2 standbys each, `lagBytes: 0`.
2. **Resource answers (before the failover)** → 200.

**Terminal – Postgres failover:**
```powershell
dc stop resource-db-1                 # kill the primary
dc logs --tail 20 resource-db         # router: "primary is down" ... "promoting standby" ... "failover done" (~6-9 s)
```
3. Postman **After the failover: resource-db has a new primary** → `failovers ≥ 1`, primary is `resource-db-2` or `-3`.
4. **After the failover: Resource still takes writes** → 200 (the write went to the new primary).

Optional, bring the old primary back as a standby (it is *fenced* if started with its old data, on purpose):
```powershell
dc rm -sf resource-db-1; docker volume rm deploy_resource-db-1-data; dc up -d --no-deps resource-db-1
```

**Terminal – MongoDB replica set (World):**
```powershell
$pw = ((Select-String '^WORLD_MONGO_PASSWORD=' deploy/.env).Line -split '=',2)[1]
dc exec world-mongo-1 mongosh -u root -p $pw --authenticationDatabase admin --quiet --eval "rs.status().members.map(m => m.name + ' ' + m.stateStr)"
dc stop world-mongo-1                 # PRIMARY steps down, a SECONDARY is elected (< 1 s)
```
Then in Postman, any `GET {{baseUrl}}/world/rooms` (e.g. the last request of Grade 7) still answers 200. `dc start world-mongo-1` → it rejoins as SECONDARY.

**Say:** pg-router (Vladlen) = health checks every 2 s, promotes the most up-to-date standby, re-points the others, fences the old primary; 5432 = writes, 5433 = reads. Mongo = native replica sets with elections.

## Grade 6 – Cache for GET requests and auth data

**Postman:** folder **Grade 6**, in order:
1. **Zombie types** with `Cache-Control: no-cache` → `X-Cache: BYPASS`.
2. **MISS or HIT**, then **again -> HIT** → `X-Cache: HIT` + `Age` header (show the **Headers** tab and the response time).
3. **Admin adds a zombie type** → 201 (a write).
4. **After the write -> MISS** → the new type is in the list: the write invalidated `zombie-service`'s entries (`INCR ver:zombie-service`), no stale answer.
5. **Course catalog** → another service's cache.
6. **Player profile** MISS → HIT → per-user entry (`:u{userId}` in the key).
7. **Auth: logout** → 204; **the same token now -> 401 TOKEN_REVOKED** (the token's `jti` is in Valkey as `auth:revoked:{jti}` until it expires).
8. **New token** for the rest.

**Say:** cached = read-mostly routes only (map 60 s, catalogs 300 s, profile 30 s per user). Auth data cached: validated tokens (`auth:tok:{sha256}`, no signature check on every call), user lookups (`auth:user:{id}` → 401 `USER_NOT_FOUND` for a deleted account), revoked tokens. If Valkey is down the gateway answers `BYPASS` and still works.

## Grade 7 – Consistent hashing + sharding

**Postman:** folder **Grade 7**
1. **The ring** → 3 nodes, 160 virtual nodes each, `ringShare` ≈ 0.33 each, `keys` per node (Console).
2. **Where does … live?** ×3 → the keys land on different nodes (`node` in each answer; Console lists them).

**Terminal:**
```powershell
dc stop cache-2
```
3. Send **Zombie types** (Grade 6) 3-4 times, then **After docker stop of one cache node** → `nodesInRing: 2`; **…and the API still answers** → 200. Only cache-2's third of the keys miss; the other keys stay on their nodes (that is the point of consistent hashing).
4. `dc start cache-2` → it joins the ring again after 10 s.

**Browser:** `docs/lab5/consistent-hashing.md` → **Say:** our ring (MD5 → 64-bit, 160 vnodes, binary search, a removed node moves only its own keys) vs **Redis Cluster** (16384 fixed hash slots, CRC16(key) mod 16384, slots moved explicitly by resharding, the client follows `MOVED`/`ASK`). Why ours: no cluster mode needed, keys move automatically when a node dies, sharding logic visible in the gateway.

## Grade 8 – 2 Phase Commit → replaced by Grade 9

**Say:** the lab allows sagas *instead of* 2PC, and we went straight to sagas: 2PC blocks every participant while the coordinator waits (locks held, the coordinator a single point of failure), sagas commit each step locally and undo with compensations. Then show Grade 9.

## Grade 9 – Long-running sagas, coordinator in the Message Broker

**Postman:** folder **Grade 9**
1. **Fund the player** ×3, **Create the player's base** → level 1.
2. **Upgrade -> saga COMPLETED** → 200 `APPLIED`, level 1 → 2, `sagaId`.
3. **Broker: the saga, its steps and its journal** → `COMPLETED`; Console: `resource.consume` (Resource DB, compensation `POST /resources/consume/{actionId}/revert`) then `base.apply-upgrade` (Base DB). Show the `journal` in the body.
4. **Resources were spent** → wood 25 → 15.
5. **Compensation: 2 upgrades at the same moment** → its script refunds the player and fires 2 upgrades in parallel; both consume resources, the first apply wins, the second apply gets `409 LEVEL_CHANGED` → the broker **reverts** the second consume. Tests: one `COMPLETED`, one `COMPENSATED`.
6. **The compensated saga** → `resource.consume: COMPENSATED`, `base.apply-upgrade: FAILED 409`; Console prints the journal (forward call, failure, compensation).
7. **Resources after** → only one upgrade was paid (wood 45 → 25).
8. **Failure at step 1** → 409 `INSUFFICIENT_RESOURCES`, nothing to compensate.
9. **Every base-upgrade saga**, **internal routes → 404** (users cannot call the compensation/apply routes), **Broker metrics** (`saga_total`).

**Browser:** Grafana → **Message Broker** → **Sagas** panels (completed / compensated / duration / in flight).
**Say:** the broker stores every saga and step in SQLite before acting, so a restarted broker resumes it; idempotency keys `{sagaId}:{step}` and `{sagaId}:{step}:compensate` make retries safe; a compensation is retried 1-2-4-8 s, then goes to the DLQ.

### Grade 9 – the craft saga (Gabriel)

**Postman:** folder **Grade 9 - craft saga (Gabriel)**, environment variable `phase` = `before`, then `after`.
1. **Log in as alice** → a seeded player that Resource knows (Resource runs with `CLIENT_MODE=mock`); the test also shows the token's `jti`.
2. **Set wood 3, metal_scraps 2**, **Craft a Barricade Kit** → `201`, craft `completed`.
3. **The craft saga in the broker** → `COMPLETED`, initiator `crafting-service`; Console: `resource.consume: SUCCEEDED | player.grant: SUCCEEDED`.
4. **Materials were spent** (wood 0, metal 0), **The item is in the inventory** (`BARRICADE_KIT`), **The same craftId again** → `200 duplicate`, no second saga.
5. **No materials left** → `409 INSUFFICIENT_RESOURCES`, the saga is `COMPENSATED` at step 1 with nothing to undo. **Internal grant revert route** → `404`.
6. Terminal: `docker compose stop player-service`, wait ~15 s, set `phase` = `after` and run the folder again (requests 12–17):
   **Craft** → `502 UPSTREAM_ERROR … ingredients returned`; **The compensated saga** → `resource.consume: COMPENSATED`, `player.grant: FAILED 503`; **The materials are back** → wood 3, metal 2; **The craft is stored as failed**. Then `docker compose start player-service`.

**Say:** crafting-service only stores the craft `pending` and calls `Broker.StartSaga` (sagaId = craftId = Resource `actionId` = Player `grantId`); the broker runs consume, then grant, and undoes the consume when the grant fails. The end also comes back as `saga.completed` / `saga.compensated`, which finish the craft and publish `item.crafted` once. If Player is stopped *during* a grant (a timeout), the broker also tries to revert the grant; that revert waits in the DLQ until Player is back (`POST localhost:8600/dlq/{id}/retry`), then the saga ends `COMPENSATED`.

## Grade 10 – Postman, diagram, DockerHub, README

1. **Postman:** this collection itself (one folder per grade, tests on every request). Folder **Grade 10** → every image has a `5.x` tag with `amd64` + `arm64`.
2. **DockerHub:** README §7 "Repository Links" → click a few images.
3. **README:** §5 "Communication Contract" → every service's "Lab 5 updates" (new endpoints + DTOs), §5.10 Message Broker sagas, §5.11 ETL.
4. **Diagram:** §3 again.

---

## If something goes wrong

| Problem | Fix |
|---|---|
| A request answers 429 / 503 | wait 5 s and send again; check `dc ps` |
| `Admin token` 401/403 | `adminKey` in the environment ≠ `ADMIN_KEY` in `deploy/.env` |
| Saga request answers 202 | the saga is still running: send the next request (the broker lookup) |
| Compensation test: both `COMPLETED` | the two upgrades ran one after the other: send the request again (it refunds and retries) |
| ETL `/status` fails | `dc logs etl-service`; the image was not built (step 3 of "Before") |
| After the demo | `dc start resource-db-1 world-mongo-1 cache-2` (or `dc --profile monitoring down` to stop everything; `down -v` also deletes the data) |
