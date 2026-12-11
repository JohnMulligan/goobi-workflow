# R.O.A.D. deployment decisions

This records what was decided for the R.O.A.D. production deployment of Goobi workflow and why. Server names, accounts, addresses and paths are deliberately left out of this repository; they are kept in a private playbook outside version control.

## Image and build

| Decision | Reason |
|---|---|
| Run the published `intranda/goobi-workflow` image, pinned to a specific tag in `.env`, and do not build from this fork | The previous image could no longer be built: it targeted Java 17 and Tomcat 8.5, and Goobi has required Java 21 and Tomcat 10 since 25.02. The fork's `Dockerfile` is current, but its default `full` stage needs plugin artefacts only intranda's build server produces |
| Replace every plugin with a current build | Plugins compiled for the old Tomcat do not load on Tomcat 10. The image supplies the standard set at start; any others are installed separately |
| Keep the application at the `/goobi` path | Existing integrations call the Goobi API under `/goobi` |

## Compose and settings

| Decision | Reason |
|---|---|
| One service definition, `docker-compose-road.yml`; `.env` sets `COMPOSE_FILE` so plain `docker compose` uses it | The earlier setup had drifted between a compose file and a hand-typed `docker run` command |
| Keep upstream `docker-compose.yml`, minus its `PW_GOOBITESTUSER` line | Avoids merge conflicts with upstream while keeping the test-user password out of the repository |
| Every setting, secret and mount path comes from a gitignored `.env`; `.env.example` is the tracked template | Nothing server-specific or secret is committed. A missing value or a missing host directory stops the start instead of silently creating an empty directory |
| `PW_GOOBITESTUSER` is never set, and startup unsets it | When set, the upstream startup resets the passwords of the test users and the `goobi` user on every start |
| JVM options follow Goobi's install guide; heap size is set per server in `.env` | Stay close to the documented configuration |

## Database

| Decision | Reason |
|---|---|
| The database runs on a separate MariaDB server; there is no database container | Move the data out of a container whose storage was not on a managed volume |
| Database name and user come from `.env` | They differ from Goobi's default name |
| Startup refuses to run against an empty database unless `ALLOW_DB_INIT=true` | The upstream startup imports a blank schema, which drops every table, whenever it counts zero tables. This had destroyed data before |
| Migration is by dump and restore; the dump is kept as the rollback | Goobi upgrades the schema on first start and that cannot be reversed |

## Startup

| Decision | Reason |
|---|---|
| `road/start.sh` replaces the image's `/run.sh` | The upstream script changes ownership across the mounted directories on every start, initialises empty databases, and hides database errors. See [startup.md](startup.md) for the full comparison |
| The upstream script is pinned by SHA-256, checked by `road/check_upstream_run.sh` and at every container start | So that a change upstream triggers a review of `road/start.sh` |
| A pin mismatch at start is a warning, not a stop | An image upgrade should not take production down before the review |
| A failed check holds the container without starting Tomcat | With `restart: unless-stopped`, exiting would loop and repeat the error. Held, the container reports unhealthy and prints the cause once |

## File permissions

| Decision | Reason |
|---|---|
| One service account owns the instance, log and metadata directories; other accounts get access through its group | The previous container ran as root and permissions had been opened up to compensate |
| Directories are `2775`, files are owner and group read/write, nothing is world-writable | New files inherit the group; access is by group membership only |
| Umask `0002` for Goobi and for the ALTO middleman | Both write into the same process folders under separate accounts. This departs from Goobi's guide, which uses `0022` |
| The ALTO middleman keeps its own account and runs in its container as that account with the service group | It previously ran as root. A container ignores host group memberships, so the group is set as the container's primary group |
| Bulk ownership and mode changes happen only in `road/set_permissions.sh`, run by hand; it reports by default and changes nothing without `--apply` and a typed confirmation | No automated process should re-own the archive |
| Startup only checks permissions | See above. The check goes one level into the metadata directory to keep startup fast |
| Host directories follow Goobi's documented layout (`/opt/digiverso/goobi`, `/opt/digiverso/logs`) | Commands in Goobi's guides then apply unchanged. Only data lives there; the software stays in the container |

## Version control

| Decision | Reason |
|---|---|
| This repository tracks how the service is run, and no instance configuration or secrets | The fork is public, and Goobi's configuration files contain tokens and passwords |
| Instance configuration is tracked in a separate private git repository at the instance directory, using `road/instance.gitignore` | This is the method in Goobi's install guide and it also records changes made through Goobi's configuration editor |
| R.O.A.D. ignore rules are appended to upstream's `.gitignore`, with `merge=union` set in `.gitattributes` | Git has no include mechanism for ignore files; union merging keeps upstream merges free of conflicts on that file |

## Where this departs from Goobi's documentation

| Goobi's guide | Here |
|---|---|
| Apache in front of Tomcat, Tomcat on localhost only | Tomcat is published directly on the configured address and port |
| LDAP, Samba, sudo rules and user home directories | Not used; the related scripts are stubs, as in the upstream image |
| Local database with a local user | Remote database |
| Umask `0022` | Umask `0002` |
| Update by replacing `goobi.war` | Update by changing the image tag; the documented backups and yearly update steps still apply |

## Not yet decided

- Ownership and permissions of the viewer hotfolder.
- Whether to put a reverse proxy with TLS in front of Tomcat.
- Whether the startup database check should verify the database server's TLS certificate.
- Garbage-collection logging and a heap dump on out-of-memory for the JVM.
