# R.O.A.D. container startup

`docker-compose-road.yml` does not use the startup script that ships in the Goobi workflow image (`/run.sh`, from `install/docker/run.sh` in this repository). It overrides the start command with `road/start.sh`, which is mounted read-only into the container. The upstream file stays in the repository unchanged.

## Why we replaced it

The upstream script changes the owner of everything under `/opt/digiverso/goobi` on every start, imports a blank database schema whenever it sees no tables, and waits for the database indefinitely without showing the error. On this server those directories hold the archive and the database is external, so each of these has to be a deliberate, manual act.

## What `road/start.sh` does differently

| Upstream `run.sh` | `road/start.sh` |
|---|---|
| Changes the owner of every file under the Tomcat directory and `/opt/digiverso/goobi` that does not belong to the service account | Changes ownership only of Tomcat's own files inside the container. Never changes ownership or modes in a mounted directory |
| No permission check | Before writing anything, checks that the service account can read, write and create files in the instance, metadata and log directories. On failure Goobi does not start and the log lists what failed |
| Creates missing directories and copies template files and default plugins as root | Does the same as the service account, with the container's umask |
| Imports `goobi_blank.sql`, which drops and recreates every table, whenever the database shows zero tables | Refuses to start on an empty database unless `ALLOW_DB_INIT=true`, and refuses to start if that flag is left on with a populated database |
| Waits for the database forever, hiding the error | Gives up after about a minute and prints the database client's error |
| Resets the passwords of the test users and the `goobi` user when `PW_GOOBITESTUSER` is set | Removed. The variable is unset at start |
| Fails on the second start of the same container when `WORKFLOW_BASE_PATH` is not `/workflow` | Handles a restart of the same container |
| Exits on error, so the restart policy loops | Holds the container without Tomcat, so it reports as unhealthy and the message is printed once |
| Supports `CONFIGSOURCE=s3` and `WORKING_STORAGE` | Not supported. Neither is used here |
| Context file for the database connection keeps default permissions | Context file is set to mode `640` |

Everything else follows upstream: mapping the container account to `WORKFLOW_UID` and `WORKFLOW_GID`, writing `GOOBI_*` environment variables into the bundled `goobi_config.properties`, renaming the web application for `WORKFLOW_BASE_PATH`, writing the database context file, copying template configuration without overwriting existing files, copying the default plugins, and starting Tomcat as the service account.

## The version of upstream `run.sh` we reviewed against

| | |
|---|---|
| File | `install/docker/run.sh` |
| SHA-256 | `12be7b14ce23e067ea82525572b6981f4a44eaf38fa1e5d24c5fd39287517505` |
| Last upstream commit touching it | `b7066acff0d6327ca32cf7452fe02f3184458746` (2026-07-16) |
| Reviewed | 2026-12-11 |

The SHA-256 is stored once, as `UPSTREAM_RUN_SH_SHA256` in `road/start.sh`. Two checks read it:

- **In the repository:** `road/check_upstream_run.sh` compares it with `install/docker/run.sh` and exits with status 1 if they differ. Run it after every merge from upstream.
- **In the container:** at every start, `road/start.sh` compares it with the `/run.sh` inside the image and prints a warning in the container log if they differ. This catches an image that is newer or older than the repository. It does not stop the start.

## When a check reports a change

1. Show what changed upstream since the reviewed commit:

   ```bash
   git diff b7066acff0d6327ca32cf7452fe02f3184458746 HEAD -- install/docker/run.sh
   ```

   If the warning came from the container and the repository still matches, the image is on a different version. Compare the image's copy directly:

   ```bash
   docker compose run --rm --no-deps --entrypoint cat workflow /run.sh | diff install/docker/run.sh -
   ```

2. Decide for each change whether `road/start.sh` needs the same change, and make it.
3. Update `UPSTREAM_RUN_SH_SHA256` in `road/start.sh` with the output of:

   ```bash
   sha256sum install/docker/run.sh
   ```

4. Update the table above (SHA-256, commit, review date) and the comparison table if behaviour changed.
5. Commit `road/start.sh` and this file together.
