# 本地演示：Auto-Ontology、PolarDB、SQLite 与双 Trino

这份指南从一套空的演示数据和应用目录开始。订单保存在 Shared PolarDB，客户维表复制到 SQLite。两个独立的 Trino 484 单节点集群通过 Gateway 22 提供同一个联邦目录，Auto-Ontology 后端从 NVIDIA 官方 `main` 构建，通过 Gateway 查询。另有一套临时双执行节点 Trino 用于性能测试。

## 1. 前置条件

- 在此仓库根目录使用 **Bash**。命令使用本机现有的 `docker-compose` v2 独立命令。如果你的安装提供 `docker compose`，将下文的命令替换为该写法。验收脚本调用 `docker-compose`，运行前也要确保它在 `PATH` 中。
- 本机已运行 Shared PolarDB with AGE 主节点。本文及验收脚本使用容器名 `shared-polardb-for-postgres-18`、Docker 宿主机端口 **5436**，容器内需有可管理数据库和角色的 `psql` 登录。应用目录需要 PolarDB 镜像提供 `vector` 和 `pg_trgm` 扩展。AGE 可以与它们共存，这个演示通过 PostgreSQL SQL 访问源表。
- Docker 容器能通过 `host.docker.internal:5436` 访问 PolarDB。在 Colima 上已验证。其他 Docker 环境需确保该名称能解析到发布 PolarDB 端口的宿主机。
- 本地工具需要 `sqlite3`、`curl`、`openssl`、`python3`、`ruby`、`rg` 和 `uv`。初始化 DuckDB 的命令使用 Python 3.13。需要能拉取 NGC、Docker Hub 镜像，以及从 DuckDB 扩展站点下载 SQLite 扩展。
- 需要可用的聊天模型和 **2048 维**嵌入模型。本机验证使用已有 MaaS 的 `best` 和 `Cohere-Embed-V5-Pro`。模型服务与密钥需要自行提供。
- 后端运行本地构建的 `auto-ontology:upstream-086b25ec`，其中包含官方 PR #634 的选库逻辑。前端从当前工作区构建为 `auto-ontology-frontend:local-branding`，包含 DeepParser Branding 设置。应用 UI、Trino A 和 Gateway 分别使用宿主机端口 **3318、3380、3382**。

以下初始化命令用于新环境。已完成的环境可从启动或验收章节继续，避免覆盖已有数据库、生成的凭据或 SQLite 文件。

## 2. 生成本地配置并初始化 PolarDB

在仓库根目录运行：

```bash
(
  set -euo pipefail
  umask 077
  mkdir -p .local-demo/trino/{data,data-b,gateway} .local-demo/benchmark/{node-a,node-b}
  # Trino 使用自己的容器 UID 访问绑定目录，凭据文件仍按 umask 077 创建。
  chmod 755 .local-demo/trino/{data,data-b} .local-demo/benchmark/{node-a,node-b}
  for file in .local-demo/.env.runtime .local-demo/.env.bootstrap \
      .local-demo/trino/.env.polar .local-demo/trino/gateway/.env.db \
      .local-demo/trino/gateway/.env.gateway.yaml; do
    if [[ -e "$file" ]]; then
      printf '配置已存在：%s\n' "$file" >&2
      exit 1
    fi
  done

  app_password=$(openssl rand -hex 24)
  reader_password=$(openssl rand -hex 24)
  gateway_password=$(openssl rand -hex 24)

  cat > .local-demo/.env.runtime <<EOF
POSTGRES_HOST=host.docker.internal
POSTGRES_PORT=5436
POSTGRES_USER=ao_demo_app
POSTGRES_PASSWORD=$app_password
POSTGRES_DATABASE=ao_orders_catalog_import
CONNECTION_STRINGS=
AUTO_ONTOLOGY_ADMIN_EMAIL=admin@ontology.local
AUTO_ONTOLOGY_ADMIN_PASSWORD=$(openssl rand -hex 24)
AUTH_SECRET=$(openssl rand -hex 32)
APP_URL=http://localhost:3318
EOF

  printf 'DEMO_APP_PASSWORD=%s\n' "$app_password" > .local-demo/.env.bootstrap
  printf 'POLAR_USER=ao_demo_reader\nPOLAR_PASSWORD=%s\n' "$reader_password" \
    > .local-demo/trino/.env.polar
  printf 'POSTGRES_USER=gateway\nPOSTGRES_DB=gateway\nPOSTGRES_PASSWORD=%s\n' "$gateway_password" \
    > .local-demo/trino/gateway/.env.db

  cat > .local-demo/trino/gateway/.env.gateway.yaml <<EOF
serverConfig:
  node.environment: ao_demo
  http-server.http.port: 8080
  monitor.http-client.connect-timeout: 2s
  monitor.http-client.request-timeout: 4s
routingRules:
  rulesEngineEnabled: false
dataStore:
  jdbcUrl: jdbc:postgresql://trino-gateway-db:5432/gateway
  user: gateway
  password: $gateway_password
  driver: org.postgresql.Driver
  queryHistoryHoursRetention: 24
monitor:
  taskDelay: 5s
clusterStatsConfiguration:
  monitorType: INFO_API
EOF
  # Gateway 容器以自身用户读取挂载的配置文件。
  chmod 700 .local-demo/trino/gateway
  chmod 644 .local-demo/trino/gateway/.env.gateway.yaml

  docker exec -i \
    --env-file .local-demo/.env.bootstrap \
    --env-file .local-demo/trino/.env.polar \
    shared-polardb-for-postgres-18 \
    sh -lc 'exec psql -X -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d postgres' <<'SQL'
\getenv app_password DEMO_APP_PASSWORD
\getenv reader_password POLAR_PASSWORD
CREATE ROLE ao_demo_app LOGIN PASSWORD :'app_password';
CREATE ROLE ao_demo_reader LOGIN PASSWORD :'reader_password';
CREATE DATABASE ao_orders_catalog_import OWNER ao_demo_app;
CREATE DATABASE ao_orders_demo;
\connect ao_orders_catalog_import
CREATE EXTENSION vector;
CREATE EXTENSION pg_trgm;
SQL
  rm .local-demo/.env.bootstrap
)
```

用编辑器在 `.local-demo/.env.runtime` 追加模型配置。下面的值是占位符，替换为你可用的接入地址、密钥和模型。文件既由 Compose 读取，也会被 Bash 验收脚本加载，值含 Shell 特殊字符时使用合适的引号。

```dotenv
DEFAULT_MODELS_ENDPOINT=https://your-model-gateway.example/v1
DEFAULT_MODELS_API_KEY=your-chat-token
DEFAULT_MODELS_MODEL=best
EMBED_ENDPOINT=https://your-embedding-gateway.example/v1
EMBED_API_KEY=your-embedding-token
EMBED_MODEL=Cohere-Embed-V5-Pro
```

如聊天和嵌入共用地址与凭据，可由 `DEFAULT_MODELS_*` 提供地址和密钥，仍应显式设置 2048 维的 `EMBED_MODEL`。配置文件均在本地忽略规则内。管理员密码在 `.env.runtime` 的 `AUTO_ONTOLOGY_ADMIN_PASSWORD` 中，源库只读密码在 `trino/.env.polar` 的 `POLAR_PASSWORD` 中。

## 3. 装载两套数据并准备 SQLite 和 DuckDB

- [seed.sql](seed.sql) 建立 6 位客户、7 笔订单的小样例，写入 `public`。
- [benchmark/seed.sql](benchmark/seed.sql) 生成 **100 万笔订单、10 万位客户、20 个地区**，写入独立的 `ao_join_bench` schema。PolarDB 中保留客户表供同库基准使用，联邦查询从 SQLite 读取复制件。

```bash
set -euo pipefail
polar_psql() {
  docker exec -i shared-polardb-for-postgres-18 sh -lc \
    'exec psql -X -qAt -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d ao_orders_demo'
}

polar_psql < .local-demo/seed.sql
polar_psql < .local-demo/benchmark/seed.sql
polar_psql <<'SQL'
GRANT USAGE ON SCHEMA public TO ao_demo_reader;
GRANT SELECT ON public.customers, public.orders TO ao_demo_reader;
SQL

for db in .local-demo/trino/data/customers.sqlite .local-demo/benchmark/customers.sqlite; do
  if [[ -e "$db" ]]; then
    printf 'SQLite 文件已存在：%s\n' "$db" >&2
    exit 1
  fi
done

csv_dir=$(mktemp -d)
(
  trap 'rm -rf "$csv_dir"' EXIT
  polar_psql <<'SQL' > "$csv_dir/small.csv"
COPY (SELECT customer_id, customer_name, region FROM public.customers ORDER BY customer_id) TO STDOUT WITH (FORMAT csv);
SQL
  polar_psql <<'SQL' > "$csv_dir/benchmark.csv"
COPY (SELECT customer_id, region FROM ao_join_bench.customers ORDER BY customer_id) TO STDOUT WITH (FORMAT csv);
SQL
  sqlite3 -bail .local-demo/trino/data/customers.sqlite <<SQL
CREATE TABLE customers (customer_id INTEGER PRIMARY KEY, customer_name TEXT NOT NULL, region TEXT NOT NULL);
.mode csv
.import "$csv_dir/small.csv" customers
SQL
  sqlite3 -bail .local-demo/benchmark/customers.sqlite <<SQL
CREATE TABLE customers (customer_id INTEGER PRIMARY KEY, region TEXT NOT NULL);
.mode csv
.import "$csv_dir/benchmark.csv" customers
SQL
)
test "$(sqlite3 .local-demo/trino/data/customers.sqlite 'SELECT count(*) FROM customers')" = 6
test "$(sqlite3 .local-demo/benchmark/customers.sqlite 'SELECT count(*) FROM customers')" = 100000

# 为 Docker 的嵌套文件挂载准备占位文件，容器内由同一只读 SQLite 文件覆盖。
touch .local-demo/trino/data-b/customers.sqlite
touch .local-demo/benchmark/node-{a,b}/customers.sqlite

uv run --no-project --python 3.13 --with duckdb python - <<'PY'
from pathlib import Path
import duckdb

root = Path(".local-demo")
for directory in ("trino/data", "trino/data-b", "benchmark/node-a", "benchmark/node-b"):
    database = root / directory / "bridge.duckdb"
    if database.exists():
        continue
    with duckdb.connect(str(database), config={"storage_compatibility_version": "v1.2.0"}) as connection:
        connection.execute("CREATE TABLE bridge_marker(id INTEGER)")
    database.chmod(0o666)
PY
```

每个 Trino 节点都用自己的空 DuckDB 桥接文件，避免多个进程争用文件锁。共享 SQLite 客户文件以只读方式挂载。桥接文件采用较早的兼容存储格式，以便 Trino 镜像自带的 DuckDB JDBC 驱动读取。

## 4. 构建 Auto-Ontology 后端并启动服务

从经过验证的 NVIDIA 官方提交构建后端，避免将本地演示或凭据带进构建上下文。Compose 的迁移服务与后端使用同一镜像；升级已有目录前先备份其数据库。

```bash
(
  set -euo pipefail
  commit=086b25ec1dbaa8f5911fb746f691d113654b650c
  src=$(mktemp -d)
  trap 'rm -rf "$src"' EXIT
  git archive "$commit" | tar -x -C "$src"
  docker build --label "org.opencontainers.image.revision=$commit" \
    -t auto-ontology:upstream-086b25ec "$src"
)
```

构建前端，再启动双 Trino、Gateway 和 Auto-Ontology：

```bash
docker build -t auto-ontology-frontend:local-branding frontend

# 后续命令沿用这个数组，请在同一个 Bash 会话中执行。
dc=(docker-compose --env-file .local-demo/.env.runtime -p ao-orders-demo \
    -f docker-compose.yml -f .local-demo/compose.yaml)

"${dc[@]}" up -d --no-build --wait --wait-timeout 180 auto-ontology-frontend
"${dc[@]}" ps -a
curl -fsS http://localhost:3382/api/public/backends
curl -fsS http://localhost:3382/metrics | rg '^io_.*trino_[ab]_TrinoStatusHealthy '
```

Gateway 应列出 `trino-a` 和 `trino-b`，两条健康指标应为 `1.0`。`trino-gateway-register` 是一次性注册任务，退出码应为 0。Gateway 的配置和查询历史存于 Compose 管理的 PostgreSQL 卷。Trino 启动脚本安装 SQLite 扩展并重建两个内存视图，试查通过后才进入 Docker 健康状态。

用本地管理员打开 [Settings → Connections](http://localhost:3318/settings/connections)，添加以下连接。每个连接先点测试，再保存。保留 `CONNECTION_STRINGS=` 为空即可使用界面管理。

| 名称 | 类型 | 主机和端口 | 用户及 schema |
|---|---|---|---|
| `ao_orders_demo` | PostgreSQL | `host.docker.internal:5436` | `ao_demo_reader`，密码取自 `.local-demo/trino/.env.polar`，选择 `public` |
| `federated_sales` | Trino | `trino-gateway:8080` | `analyst`，密码留空，catalog 填 `federated_sales`，选择 `default` |

等采集完成。日志应显示 `federated_sales` 成功采集两个视图。

```bash
"${dc[@]}" logs --tail 80 ingestion-service
```

这套演示保留了原始 [订单与客户 Ossie YAML](orders-customers.ossie.yaml)。如需演示**小样例**的 Ossie 导入，可在首次启动应用后、**登记 PolarDB 连接之前**运行 `bash .local-demo/import-model.sh true`，再登记连接。这样可避免手写 Ossie 的生成 ID 与已采集的同名目录冲突。下面的百万订单语义模型则绑定到**已采集**的新视图。

## 5. 导入百万订单语义模型

[semantic-view.yaml](benchmark/semantic-view.yaml) 定义“百万订单地区汇总”、四个字段映射和两个 SQL 指标。目录对象 ID 由各实例分配，先从新实例导出 `federated_sales`，再用新目录 ID 重新绑定模板。以下代码会认证、导出、重绑、以追加方式导入，并重新导出核对。

```bash
(
  set -euo pipefail
  source .local-demo/.env.runtime
  umask 077
  staging=$(mktemp -d)
  trap 'rm -rf "$staging"' EXIT
  auth="$staging/cookies"

  printf '{"email":"%s","password":"%s"}' "$AUTO_ONTOLOGY_ADMIN_EMAIL" "$AUTO_ONTOLOGY_ADMIN_PASSWORD" |
    curl -fsS -c "$auth" -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
      --data-binary @- "$APP_URL/api/auth/sign-in/email" >/dev/null

  database_id=$(curl -fsS -b "$auth" "$APP_URL/api/datasources/dbs" | ruby -rjson -e '
    rows=JSON.parse(STDIN.read).fetch("data")
    db=rows.find { |r| r["name"] == "federated_sales" }
    abort "等待 federated_sales 采集完成" unless db
    puts db.fetch("id")
  ')
  export_body=$(printf '{"format":"auto_ontology","databases":["%s"]}' "$database_id")
  export_model() {
    curl -fsS -b "$auth" -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
      --data "$export_body" "$APP_URL/api/model/export"
  }
  export_model > "$staging/before.yaml"

  ruby -ryaml - .local-demo/benchmark/semantic-view.yaml "$staging/before.yaml" > "$staging/import.yaml" <<'RUBY'
template, live = ARGV.map { |path| YAML.safe_load(File.read(path), aliases: true) }
definition = template.fetch("semantic_layer")
term = definition.fetch("terms").first
abort "术语已存在，跳过重复导入" if live.dig("semantic_layer", "terms").any? { |item| item["name"] == term["name"] }

template_table = template.dig("data_layer", "databases", 0, "schemas", 0, "tables", 0)
database = live.dig("data_layer", "databases", 0)
schema = database.fetch("schemas").find { |item| item["name"] == "default" }
table = schema&.fetch("tables")&.find { |item| item["name"] == template_table["name"] }
abort "目录还没有基准视图，请等待采集完成" unless table

columns = table.fetch("columns").to_h { |column| [column.fetch("name"), column.fetch("id")] }
id_map = template_table.fetch("columns").to_h { |column| [column.fetch("id"), columns.fetch(column.fetch("name"))] }
term["represents"] = [table.fetch("id")]
term.fetch("columns_attributes").each { |attribute| attribute["column_id"] = id_map.fetch(attribute["column_id"]) }
definition.dig("sql_attributes", "manual").each do |metric|
  metric["sql_column_is"] = metric.fetch("sql_column_is").map { |id| id_map.fetch(id) }
end
schema["tables"] = [table]
database["schemas"] = [schema]
puts YAML.dump("data_layer" => {"databases" => [database]}, "semantic_layer" => definition)
RUBY

  curl --fail-with-body -sS -b "$auth" -H "Origin: $APP_URL" \
    -F "file=@$staging/import.yaml" "$APP_URL/api/model/import?replace=false&embed=true"
  printf '\n'
  export_model > "$staging/after.yaml"
  ruby -ryaml - "$staging/import.yaml" "$staging/after.yaml" <<'RUBY'
wanted, actual = ARGV.map { |file| YAML.safe_load(File.read(file), aliases: true).fetch("semantic_layer") }
term = wanted.fetch("terms").first
saved = actual.fetch("terms").find { |item| item["name"] == term["name"] }
abort "术语绑定不一致" unless saved && saved["represents"] == term["represents"] && saved["description"] == term["description"]
attributes = ->(item) { item.fetch("columns_attributes").to_h { |a| [a["column_id"], [a["name"], a["description"]]] } }
abort "字段映射不一致" unless attributes.call(saved) == attributes.call(term)
metric_sql = ->(items) { items.to_h { |item| [item["name"], item["sql"]] } }
actual_metrics = actual.fetch("sql_attributes").values.flatten.select { |item| item["term_id"] == saved["id"] }
abort "SQL 指标不一致" unless metric_sql.call(actual_metrics) == metric_sql.call(wanted.dig("sql_attributes", "manual"))
puts "PASS: 术语、4 个字段映射、2 个 SQL 指标回读一致。"
RUBY
)
```

首次导入响应应显示创建 **1 个术语、4 个字段映射、2 个 SQL 属性**，并写入 7 条语义向量。然后可直接运行一次无源限制的 Chat 验收：

```bash
bash .local-demo/benchmark/chat-pushdown.sh semantic-en
```

## 6. 运行性能测试

性能脚本使用独立的两节点 Trino 和测量 PostgreSQL TCP 负载的代理。Compose 为两个性能测试节点各设 4 GiB 的容器内存上限。为它们和常驻服务预留足够的 Docker 内存。此测试不经过 Gateway 或 Chat。

```bash
set -o pipefail
bench=("${dc[@]}" -f .local-demo/benchmark/compose.yaml)
"${bench[@]}" up -d --no-build bench-worker

# 复用同一版本、同一架构的 Trino 已下载的 SQLite 扩展。
(
  set -euo pipefail
  extension_dir=$(mktemp -d)
  trap 'rm -rf "$extension_dir"' EXIT
  docker cp ao-orders-trino:/tmp/.duckdb/extensions "$extension_dir/"
  for service in bench-coordinator bench-worker; do
    container=$("${bench[@]}" ps -q "$service")
    docker exec "$container" mkdir -p /tmp/.duckdb
    docker cp "$extension_dir/extensions" "$container:/tmp/.duckdb/"
  done
)
# 等到输出包含两个 active 节点再开始。
"${bench[@]}" exec -T bench-coordinator trino --execute \
  "SELECT node_id, state FROM system.runtime.nodes"

docker exec -i --env-file .local-demo/trino/.env.polar auto-ontology python -u - \
  < .local-demo/benchmark/run.py | tee /tmp/ao-join-benchmark.txt
docker exec -i --env-file .local-demo/trino/.env.polar auto-ontology python -u - \
  < .local-demo/benchmark/pushdown.py | tee /tmp/ao-pushdown-benchmark.txt

"${bench[@]}" stop bench-worker bench-coordinator bench-wire
```

| 脚本 | 运行内容 |
|---|---|
| [benchmark/run.py](benchmark/run.py) | PolarDB 同库单后端 JOIN、Trino 广播 JOIN 和分区 JOIN。每种预热后测五次，核对全部结果。PolarDB 同库另输出 Hash 算子内存。 |
| [benchmark/pushdown.py](benchmark/pushdown.py) | 在两种 JOIN 策略下交替测原始输入和 PolarDB 预聚合输入，各五次。输出实际输入行数、代理测得的 PolarDB TCP 负载、Trino 内部交换量、查询峰值内存和执行计划。 |

正确性基准固定为 **20 个地区、每区 50,000 单、合计 1,000,000 单和 500,005,000.00 销售额**。耗时因机器和缓存而异。在本机聚合下推实验中，PolarDB 发出数据从约 **24.59 MiB** 降至 **3.13 MiB**。PolarDB 的 Hash 算子内存和 Trino 的查询级内存是不同统计口径。

## 7. 运行双向 Gateway 故障切换验收

确认两个 Trino 和 Gateway 都健康、百万订单语义模型已导入、模型服务可用，再执行：

```bash
set -o pipefail
bash .local-demo/benchmark/check-gateway-failover.sh 2>&1 |
  tee /tmp/ao-gateway-failover.txt
```

脚本先停止 A，校验 Chat 经 Gateway 路由到 B。恢复 A 后停止 B，校验 Chat 路由到 A。两个请求使用同一自然语言问题，省略目标数据源和视图名。脚本检查生成的 SQL 命中 `federated_sales.default.benchmark_orders_by_customer_region`，按本次 Chat 的 SQL 和时间窗口核对 Gateway 查询记录，再和独立 PolarDB 查询逐行比较全部 20 个地区。

成功时会输出 `PASS: Both failover directions verified.`，并在退出时输出 `RESTORED: Trino A and B are healthy in Docker and Gateway.`。任一步失败仍会尝试恢复 A、B 并保留非零退出状态。恢复失败时，先排查对应容器和 Gateway 的状态。

```bash
"${dc[@]}" ps
"${dc[@]}" logs --tail 80 trino trino-b trino-gateway
curl -fsS http://localhost:3382/metrics | rg '^io_.*trino_[ab]_TrinoStatusHealthy '
```

## 排查要点

- **Settings 里没有 Connections**：确认运行中的后端与采集服务都使用空的 `CONNECTION_STRINGS`。修改环境文件后用同一组 Compose 参数重建服务。
- **Gateway 可访问但视图缺失**：检查 A、B 的启动日志、SQLite 文件挂载和 DuckDB 桥接文件权限。两个视图由启动脚本创建。
- **导入遇到目录 ID 冲突**：百万订单模型要先从当前实例重新导出并重绑；小样例原始 Ossie 要在采集同名源库之前导入。
- **Chat 无 SQL 或没有结果**：先检查模型接口是否可用、语义导入是否写入向量，以及当前运行的后端是否是包含 #634 的本地源码镜像。若 Trino 已可直接返回结果，再检查 Gateway 查询历史是否有对应的 Chat SQL。
