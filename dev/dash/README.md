<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# GPU Driver Dashboard

GPU Driver Dashboard is one door to the development apps of bc250-windows-driver. It has two tabs:

- **Development** starts the development apps in `dev/`. Each app opens in a window of its own, which keeps running
  when the dashboard closes. There are no apps in `dev/` yet.
- **Wiki** serves the project's wiki from the checkout with `mkdocs serve`. It opens in the browser and rebuilds on
  every save. With **Wiki on the network** checked, the other devices on the network can open it too.

GPU Driver Dashboard is a development app. It runs from the checkout it lives in. It has no releases of its own.

## Start it

From the repository's root, with the project's venv `.venv-windows`:

| | Windows |
|---|---|
| Open it | `dev\dash\run.ps1` |
| Start-menu entry and Desktop shortcut | `dev\dash\install.ps1` |

The installer takes these options:

- `--no-desktop-shortcut`
- `--uninstall`
- `--uninstall --purge`, which also removes the logs

The installer copies nothing. The menu entry starts the app of the checkout you installed it from.

## A development app

The dashboard finds every app in `dev/` when its window opens. An app is a folder in `dev/` with:

- a package whose `__init__.py` names `APP_NAME = "..."` and `APP_ID = "..."`
- a `run.ps1` that starts it
- its icon, `images/<APP_ID>.webp`

An app without its `run.ps1` gets a gray tile.

The logs are in `%LOCALAPPDATA%\bc250-windows-driver\gpu-driver-dashboard`: `apps\<folder>.log` for each app, and
`local\` for the wiki's server.

## License

GPL-3.0-or-later, see [LICENSE](LICENSE).
