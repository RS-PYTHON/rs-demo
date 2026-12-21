# Local mode

The **local mode** runs the whole RS-Python system on your computer with [Docker Compose](https://docs.docker.com/compose/):
the rs-server services, rs-dpr-service, the mockups of the stations, the databases, an S3 object storage, Prefect,
Dask and a Jupyter server. It is used by the developers to develop and test their changes, and by the CI to run the
demo notebooks. There is no authentication: all the users have all the rights.

The differences with the cluster mode are summarised in
[Developers and contributors](https://github.com/RS-PYTHON/rs-documentation/blob/develop/docs/developers/index.md#local-mode-and-cluster-mode).

## Prerequisites

- [Docker](https://docs.docker.com/engine/install/) with the Compose plugin.
- A machine that can run a **privileged** k3s container. Only use this setup on a trusted development machine or CI
  runner: privileged containers have extensive access to the host. Rootless Podman is not supported by this setup.
- A GitHub [personal access token](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)
  (classic) with the `read:packages` permission, to pull the Docker images from the
  [GitHub Container Registry](https://github.com/orgs/RS-PYTHON/packages).
- The rs-demo repository:

    ```shell
    git clone https://github.com/RS-PYTHON/rs-demo.git
    cd rs-demo
    ```

## Run

```shell
# Log in to the GitHub Container Registry, with your GitHub login and your personal access token
docker login ghcr.io

# Pull the latest images
cd local-mode
docker compose pull

# Run all the services. Always remove the volumes before, or the catalog database initialisation fails.
docker compose down -v; docker compose up  # add -d to run in the background
```

The service and processor images must include the Kubernetes Job launcher and the runner respectively.
For a private processor image, k3s cannot use Docker's registry login automatically. After Compose starts, import
the image already pulled by Docker (repeat for each processor you intend to run):

```shell
bash k3s/import-image.sh dask-eopf-mockup
# e.g. bash k3s/import-image.sh dask-l0 dask-s1ard
# Also import dask-cpm3 when running a SAFE conversion.
```

The k3s image store is separate from Docker's and persists across `docker compose down`, but **not** across
`docker compose down -v`. Re-import the images after removing the volumes. The notebook CI imports the mockup
automatically, including when a test tag is used.

Near the end of the logs, the Jupyter server displays its URL, e.g.
`http://127.0.0.1:8888/lab?token=612cb124335d9ab80a5a6414631a7df186b2401234050001`. Open it in your browser (the token
changes each time the containers are restarted), then open the notebooks of the `demos` or `tutorials` folders:

![Jupyter](images/jupyter.png)

The Jupyter environment contains the [rs-client-libraries](https://github.com/RS-PYTHON/rs-client-libraries) and
all the environment variables to call the local services. The notebooks run in the Jupyter container, not in your
local Python environment.

To stop everything and remove the volumes:

```shell
docker compose down -v
```

## Services

The [docker-compose.yml](https://github.com/RS-PYTHON/rs-demo/blob/develop/local-mode/docker-compose.yml) file runs:

| Services | URL | Description |
|---|---|---|
| `nginx` | <http://localhost> | Exposes the services behind a single address, like the Envoy Gateway in cluster mode. The Swagger page is at <http://localhost/docs> (for display only). |
| `rs-server-*` | e.g. <http://localhost:8001/docs> (AUXIP), <http://localhost:8002/docs> (CADIP), <http://localhost:8003/catalog/api.html> (catalog), <http://localhost:8005/docs> (PRIP) | The rs-server services. |
| `rs-dpr-service` | | rs-dpr-service; EOPF processing and SAFE conversions each run in a Kubernetes Job. |
| `k3s`, `k3s-init` | | A local Kubernetes server for driver Jobs, and a one-shot initializer for RBAC, S3 credentials and the service account token. |
| `adgs-station`, `cadip-station`, `lta-station`, `prip-station` | | Mockups of the stations, from [rs-testmeans](https://github.com/RS-PYTHON/rs-testmeans). |
| `stac-browser-*` | <http://localhost:8101> (AUXIP), <http://localhost:8102> (CADIP), <http://localhost:8103> (catalog), <http://localhost:8105> (PRIP) | The STAC browsers. |
| `prefect-server`, `prefect-worker-*` | <http://localhost:4200> | The Prefect server and one worker per work pool. |
| `dask-*` | | One container per Dask cluster (staging, Level-0, Cristal Level-0, S1 ARD, S3 OLCI, mockup...). Each one runs its own Dask Gateway server, as there is no central Dask Gateway in local mode (see [Dask images](https://github.com/RS-PYTHON/rs-workflow-env/blob/develop/docs/dask_images.md)). |
| `postgres`, `catalog-db` | | The PostgreSQL databases: jobs, performance indicators, and the [pgstac](https://github.com/stac-utils/pgstac) catalog. |
| `seaweedfs-s3` | <http://localhost:9101> | The [SeaweedFS](https://github.com/seaweedfs/seaweedfs) S3 object storage, with the `S3_ACCESSKEY` and `S3_SECRETKEY` credentials of the `.env` file. |
| `jupyter` | <http://localhost:8888> | The Jupyter server. |

The configuration of the services (stations, buckets...) is in the
[local-mode](https://github.com/RS-PYTHON/rs-demo/tree/develop/local-mode) folder (`.env`, `config/`).

If pulling an rs-dpr-service image fails with `manifest unknown` after a Python or Dask version change, check the
[publication workflow](https://github.com/RS-PYTHON/rs-dpr-service/actions/workflows/publish-binaries.yml) of
rs-dpr-service: the images built with the `latest-temp-cicd` tag are tagged `latest` only after the demo tests pass.
Only the image tag includes the Python and Dask versions; the service and nginx upstream are named `rs-dpr-service`.

The Job template is in `local-mode/k3s/processing_job.yaml`: its resource requests and limits apply to the driver,
with shared local defaults for every processor (requests: 500m CPU / 4Gi memory; limits: 1 CPU / 4Gi memory),
separately from `DASK_MEMORY_EOPF` and `DASK_CORES_EOPF` for Dask workers. The template uses `IfNotPresent` so k3s
runs images imported from Docker, plus `hostNetwork` and the Docker DNS to reach Compose services. EOPF Jobs connect
to their Dask cluster; SAFE conversion Jobs use the CPM3 image and a local threaded Dask scheduler. The service
logs Job creation and the observed Pod `Running` phase (not a readiness guarantee), relays runner logs, and retries
interrupted Kubernetes log reads with timestamp-based, best-effort resumption.
`k3s/rbac.yaml` mirrors the permissions of the rs-dpr-service Helm chart; keep these permissions in sync when the
chart changes. This local setup does not configure a ResourceQuota or LimitRange. The k3s ServiceAccount token is
stored in a Docker volume, not in the service image.

For Prefect log streaming, nginx rewrites `/dpr/processes/<processor>/jobs/<job-id>/logs` to
`/dpr/jobs/<job-id>/logs`, matching the cluster HTTPRoute behaviour. Buffering is disabled for this SSE route.
After changing `nginx.conf` in a running local setup, validate and reload it with
`docker compose exec nginx nginx -t && docker compose exec nginx nginx -s reload`.

The service's default template uses 16Gi; the 4Gi local override leaves room for the other Compose services.
Increase it only when the workload requires it and the local node has enough allocatable capacity.
A Pod stuck in `Pending` with `Insufficient memory` has not started the processor.
Neither template sets a startup timeout or execution deadline by default.

## Test your local source code

To test your local source code without rebuilding the Docker images, mount it in the containers. For example, if
your rs-server repository is in `/my/local/rs-server`:

1. Copy the Docker Compose file: `cp docker-compose.yml docker-compose-debug.yml`
2. Mount your source code in the containers of `docker-compose-debug.yml`, e.g.:

    ```yaml
    rs-server-adgs:
      # ...
      volumes:
        - /my/local/rs-server/services/common/rs_server_common:/usr/local/lib/python3.13/site-packages/rs_server_common
        - /my/local/rs-server/services/adgs/rs_server_adgs:/usr/local/lib/python3.13/site-packages/rs_server_adgs
        - /my/local/rs-server/services/adgs/config:/usr/local/lib/python3.13/site-packages/config
    ```

3. Run it: `docker compose -f docker-compose-debug.yml up -d`

The same method applies to the rs-client-libraries source code in the `jupyter` and `prefect-*` containers, or to
the rs-dpr-service source code. To debug with breakpoints, attach your IDE to the containers, e.g. with the
[Visual Studio Code Dev Containers](https://code.visualstudio.com/docs/devcontainers/attach-container) extension.

### Debug EOPF and processor code

Follow [Debug a processor locally](https://github.com/RS-PYTHON/rs-documentation/blob/develop/docs/developers/debug-processor.md)
for the complete VS Code tutorial: use an existing processor image, mount the processor checkout, prepare a
private configuration copy, and launch EOPF directly with a single-process Dask `LocalCluster`.
Attaching only to rs-dpr-service or to the normal runner does not automatically debug the processor subprocess.
The old processor/service `localcluster` image is not required.

For local SeaweedFS, connect the debug container to `rspy-network` and use `http://seaweedfs-s3:9000`.
Neither k3s nor a Gateway cluster is needed for this debug execution.
Normal API executions still run in Jobs; their experimental `local_cluster` setting creates a `LocalCluster`
inside the driver pod, not inside rs-dpr-service.

## Run all the notebooks

The CI runs all the notebooks in local mode, with the
[`run-notebooks.sh`](https://github.com/RS-PYTHON/rs-demo/blob/develop/local-mode/run-notebooks.sh) script, to test
the Docker images before publishing them (see [Repositories and CI/CD](https://github.com/RS-PYTHON/rs-documentation/blob/develop/docs/developers/ci-cd.md)).
The notebooks listed in `local-mode/scripts/ignored-notebooks.txt` are skipped.

## Detect blocking calls with BlockBuster

The rs-server services and rs-dpr-service are asynchronous: a blocking call made from an asyncio event loop (file or
network I/O, `time.sleep`, a synchronous HTTP or database client...) freezes all the requests of the service.
[BlockBuster](https://github.com/cbornet/blockbuster) detects these calls and raises a `BlockingError` at the place of
the call. The local mode is where it is used to test the whole system:

- In the Docker images built by the CI for the branches (including the `latest` images of `develop`), BlockBuster is
  installed and `INSTALLED_BLOCKBUSTER=true`. It is activated at the startup of a service if `RSPY_LOCAL_MODE` is also
  true, which is the case in local mode (`local-mode/.env`). The services log a warning:
  `BlockBuster is activated: blocking calls in the event loops will be reported as errors`.
- **It is disabled in production**: the release images (built from a git tag) don't contain BlockBuster, and the
  clusters run with `RSPY_LOCAL_MODE=0` (see `docker-compose-cluster.yml`).
- After running the notebooks, [`test-rs-demo.sh`](https://github.com/RS-PYTHON/rs-demo/blob/develop/test-rs-demo.sh)
  searches the logs of each service for `BlockingError: Blocking call to`. If some are found, it writes them with
  their traceback in `local-mode/notebook-outputs/blocking-errors.log`, prints the beginning of this file, and exits
  with an error **even if all the notebooks succeeded**.

To check it on your computer, run the services and the notebooks, then search the logs:

```shell
cd local-mode
docker compose logs --no-log-prefix | grep -B 30 -A 10 "BlockingError: Blocking call to"
```

A `BlockingError` is a bug of the service that logged it, not of the notebooks: the traceback tells which function
called which blocking function (e.g. `Blocking call to io.TextIOWrapper.read`, `os.stat` or `socket.socket.connect`).
The errors can also appear after a `--- Logging error ---` line (Python doesn't raise the exceptions of the log
handlers, it prints them), or be hidden behind a `500` response or a failed job when the code catches the exception.
Fix it in the repository of the service, usually by running the blocking function in a thread:

```python
# Before: BlockingError: Blocking call to io.TextIOWrapper.read
with open(path, encoding="utf-8") as f:
    content = json.load(f)

# After
def read_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)

content = await asyncio.to_thread(read_json, path)
```

See the developer documentation of [rs-server](https://github.com/RS-PYTHON/rs-server/blob/develop/docs/doc/dev/developer_manual.md#detect-blocking-calls-with-blockbuster)
and [rs-dpr-service](https://github.com/RS-PYTHON/rs-dpr-service/blob/develop/docs/doc/index.md#detect-blocking-calls-with-blockbuster)
for the other kinds of errors, the unit tests, and how to allow a harmless blocking call.
