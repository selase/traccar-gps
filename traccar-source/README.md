# Traccar from source (experiment)

Builds Traccar from its latest code on GitHub and runs it without Docker.
This is separate from [`deploy/traccar`](../traccar/README.md), which runs the official Docker image. Try it locally first.
To put a from-source build on a server, use [`server/`](server/README.md).

## Run it

```bash
cd deploy/traccar-source
./setup.sh        # get the code, build it (downloads Java 21 into work/jdk if missing)
./setup.sh run    # start it; Ctrl+C stops it
```

Then:
1. Open `http://localhost:8092` and sign up. The first account becomes the administrator.
2. Copy the four lines `run` prints into the school system's `.env`, then run `php artisan config:clear`.

To get newer code later, run `./setup.sh update`. Your data is kept.

## What it does

| Step | What happens |
|---|---|
| Code | Clones `traccar/traccar` (server, Java) and `traccar/traccar-web` (web page, React) into `work/src` |
| Build | `./gradlew assemble` builds the server, `npm run build` builds the web page |
| Assemble | Copies the result into `work/traccar`, using the same layout as the official install |
| Run | `java -jar tracker-server.jar conf/traccar.xml` |

## Files

| File | What it is |
|---|---|
| `setup.sh` | The script |
| `traccar.xml` | Settings template; `{{…}}` values are filled from `.env` |
| `.env` | Tokens, local app address, web port, and which code to build (`TRACCAR_REF`: `master` or a tag like `v6.18.1`). Created on first run, private |
| `work/` | Java (`work/jdk`, if downloaded), source code, the build, Traccar's database (`work/traccar/data`) and logs. Not committed; delete it to start over |

## Differences from the Docker version

- **Code:** the latest code (or any tag), not a published release.
- **Database:** a local file (H2) instead of Postgres. Fine for testing, not for production.
- **Protocols:** only the five we use are switched on (`protocols.enable`).
- **Web port:** 8092, because 8082 is already in use on this computer.
- **No HTTPS or access gate:** this is local only.
