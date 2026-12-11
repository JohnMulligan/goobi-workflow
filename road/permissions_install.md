# File permissions for the R.O.A.D. Goobi workflow server

One service account, `goobi`, owns everything Goobi workflow reads and writes. Other accounts (the ALTO middleman, administrators) get access by joining the `goobi` group. Directories carry the setgid bit so new files inherit the group, and nothing is world-writable.

Run every block on the server, in order, in the same shell. Each block can be repeated safely. The viewer hotfolder is not covered here.

## 1. Set the variables

Adjust the values, then paste the block. `ADMIN_USERS` and `MIDDLEMAN_USER` must be existing accounts.

```bash
export GOOBI_UID=3000
export GOOBI_GID=3000
export INSTANCE_DIR=/opt/digiverso/goobi
export METADATA_DIR=/path/to/goobi/metadata
export LOG_DIR=/opt/digiverso/logs
export REPO_DIR=/path/to/goobi-workflow
export MIDDLEMAN_USER=CHANGEME
export ADMIN_USERS="admin1 admin2"
```

## 2. Check that the ids are free and the storage accepts ownership changes

Both `getent` commands must print nothing. If either prints a line, pick another number in step 1.

```bash
getent passwd "$GOOBI_UID"
getent group "$GOOBI_GID"
id "$MIDDLEMAN_USER"
findmnt -no SOURCE,FSTYPE,OPTIONS -T "$METADATA_DIR"
```

If the metadata directory is on NFS or another network file system, ownership may have to be changed on the storage host instead, using the same numeric ids.

## 3. Create the service account

```bash
getent group goobi >/dev/null || sudo groupadd --gid "$GOOBI_GID" goobi
getent passwd goobi >/dev/null || sudo useradd --uid "$GOOBI_UID" --gid goobi \
  --no-create-home --home-dir "$INSTANCE_DIR" --shell /usr/sbin/nologin goobi
id goobi
```

## 4. Add the middleman and the administrators to the group

```bash
for u in $MIDDLEMAN_USER $ADMIN_USERS; do sudo usermod -aG goobi "$u"; done
getent group goobi
```

Group membership takes effect at the next login of each account. Services running under those accounts must be restarted.

## 5. Stop Goobi workflow

Ownership must not change underneath a running instance.

```bash
cd "$REPO_DIR" && docker compose stop
```

## 6. Create the directories

```bash
sudo install -d -o goobi -g goobi -m 2775 \
  "$INSTANCE_DIR" \
  "$INSTANCE_DIR"/{activemq,config,lib,rulesets,scripts,static_assets,tmp,xslt} \
  "$INSTANCE_DIR"/plugins \
  "$LOG_DIR"
test -d "$METADATA_DIR" && echo "metadata directory found" || echo "ERROR: $METADATA_DIR does not exist"
```

## 7. Point the container at the account

```bash
cd "$REPO_DIR"
sed -i -e "s/^WORKFLOW_UID=.*/WORKFLOW_UID=$GOOBI_UID/" \
       -e "s/^WORKFLOW_GID=.*/WORKFLOW_GID=$GOOBI_GID/" \
       -e "s/^GOOBI_UMASK=.*/GOOBI_UMASK=0002/" .env
chmod 600 .env
grep -E '^(WORKFLOW_UID|WORKFLOW_GID|GOOBI_UMASK|GOOBI_INSTANCE_DIR|GOOBI_METADATA_DIR|GOOBI_LOG_DIR)=' .env
```

The three directory lines printed must match the paths from step 1.

## 8. Report what ownership and modes would change

`road/set_permissions.sh` is the only place where ownership and modes are changed in bulk. Nothing runs it automatically. It reads the account ids and the three directories from `.env`. Without `--apply` it changes nothing and only counts the entries that are wrong, with examples:

```bash
cd "$REPO_DIR" && sudo road/set_permissions.sh
```

## 9. Apply the changes

Review the report first. The script asks for confirmation before it changes anything. It sets owner and group to the service account, directories to `2775`, and files to owner and group read/write without world write; execute bits are left as they are. The metadata tree can take a long time.

One directory at a time:

```bash
cd "$REPO_DIR"
sudo road/set_permissions.sh --apply instance
sudo road/set_permissions.sh --apply logs
sudo road/set_permissions.sh --apply metadata
```

Then confirm that every count is 0:

```bash
sudo road/set_permissions.sh
```

## 10. Make the middleman write group-writable files

The middleman keeps its own account, so the files it creates must stay writable for the `goobi` group. If it runs as a systemd service, replace `MIDDLEMAN_UNIT` with its unit name:

```bash
sudo systemctl edit MIDDLEMAN_UNIT
```

Add these lines, save, then restart the unit:

```ini
[Service]
UMask=0002
```

```bash
sudo systemctl restart MIDDLEMAN_UNIT
```

If it is started another way, set `umask 0002` in its start script.

## 11. Verify

Every `find` must print nothing, and both write tests must print `ok`.

```bash
for d in "$INSTANCE_DIR" "$LOG_DIR" "$METADATA_DIR"; do
  sudo find "$d" \( ! -user goobi -o ! -group goobi \) -print -quit
  sudo find "$d" -type d ! -perm 2775 -print -quit
  sudo find "$d" -perm -o=w ! -type l -print -quit
done
sudo -u goobi sh -c "touch '$METADATA_DIR/.perm_test' && echo ok"
sudo -u "$MIDDLEMAN_USER" sh -c "touch '$METADATA_DIR/.perm_test' && echo ok"
stat -c '%U:%G %a %n' "$INSTANCE_DIR" "$LOG_DIR" "$METADATA_DIR"
```

The test file `.perm_test` can be removed afterwards with `sudo rm "$METADATA_DIR/.perm_test"`.

## 12. Start Goobi workflow

```bash
cd "$REPO_DIR" && docker compose up -d && docker compose logs -f workflow
```

Startup never changes ownership or modes on these directories. Before Tomcat starts, the container checks that the service account can read and write the instance, metadata and log directories. If it cannot, Goobi workflow does not start: the container stays up, reports as unhealthy, and the log lists each directory or file that failed. Correct them with steps 8 and 9, then run `docker compose restart workflow`.
