# RackBuilder for LibreNMS

Visual rack elevations inside LibreNMS. Lay out your racks, mount servers, link each node to a
LibreNMS device and watch live up/down status right on the rack.

![RackBuilder showing the front and rear of a 42U telecom rack with live status lights](docs/screenshot.png)

## Install

Run this on the LibreNMS server:

```bash
curl -fsSL https://raw.githubusercontent.com/darkfritz2/RackBuilder-Plugin-for-Librenms/main/install.sh | sudo bash
```

Then open **Overview → Plugins → RackBuilder** in LibreNMS. The menu entry is shown to admins.

The same command **updates** RackBuilder to the latest version. It is safe to run at any time and
never touches your rack data.

If LibreNMS isn't in `/opt/librenms`, or you want a specific branch or tag:

```bash
curl -fsSL https://raw.githubusercontent.com/darkfritz2/RackBuilder-Plugin-for-Librenms/main/install.sh | sudo LIBRENMS_DIR=/srv/librenms RACKBUILDER_REF=main bash
```

No `curl`? Use `wget -qO- <same URL> | sudo bash`. Prefer to read the script first? Download
`install.sh`, look it over, and run `sudo bash install.sh`. From a git clone of this repository,
`sudo bash install.sh` installs the files of that clone.

### What the installer does

1. Downloads this repository and copies the plugin to `<librenms>/app/Plugins/RackBuilder`.
2. Cleans up an older manual install, i.e. a `RackBuilderProvider` line in `bootstrap/providers.php`.
3. Fixes file ownership and, on SELinux systems, the file labels.
4. Registers the small `package/` folder with LibreNMS's own `lnms plugin:add`.
5. Creates the database tables, if they don't exist yet.
6. Clears the caches, restarts PHP-FPM, and checks that the API routes are registered.

It does not edit any file that belongs to LibreNMS.

## Requirements

- LibreNMS **26.10 or newer**, installed from git, which is the standard install.
  Tested on 26.10, 26.11 and 26.12 (PHP 8.4, Laravel 13).
- Root access to the LibreNMS server, and `curl` or `wget`.

## Features

- **Front and rear views** of 42U / 48U racks. The rear view is mirrored, like looking at the real thing from behind.
- **Telecom racks** with 6U side panels (left and right).
- **Full-width and half-width servers**, mounted front, rear or both. Multi-node chassis supports 1, 2 or 4 nodes.
- **Live status lights** per node: up, recently rebooted, down, disabled and not linked. They refresh every minute.
- **Drag and drop** to move servers, with a preview that shows whether the spot is free.
- **Device search** to link nodes to LibreNMS devices. Node names link straight to the device page.
- **Rack summary**: U used, number of servers and nodes, and a status breakdown.
- **Compact / normal view, zoom and fit to screen**, plus a **print-friendly layout**.
- **Dark and light themes**, following LibreNMS.
- **Permissions**: anyone logged in can view racks, but only admins can change them. The API enforces this.
- **Survives LibreNMS updates** (see [How it works](#how-it-works)).

## LibreNMS updates

There's nothing to do. `daily.sh` re-installs the RackBuilder package after every update, and any
new database changes run with LibreNMS's own migrations.

## Uninstall

```bash
sudo bash /opt/librenms/app/Plugins/RackBuilder/install.sh --uninstall
```

This removes the plugin files and its Composer package. Your rack data stays in the database
(`rack_builder_racks`, `rack_builder_servers`, `rack_builder_nodes`) until you drop those tables
yourself.

## How it works

LibreNMS automatically loads a plugin's **menu entry and page** from `app/Plugins/<Name>/`, but not
its API routes or database migrations. Adding the plugin to `bootstrap/providers.php` works, but
that file belongs to LibreNMS. The next update then fails with a git conflict, or silently drops
the line, and RackBuilder's API returns 404.

To avoid that, the routes and migration live in `package/`, a tiny Composer package. The installer
registers it with LibreNMS's official `lnms plugin:add` command. That command records it in
`composer.plugins.json`, which git ignores and which `daily.sh` re-installs after every update.

```
install.sh                      installer / updater / uninstaller
rackbuilder-plugin/             copied to <librenms>/app/Plugins/RackBuilder
├── Menu.php, Page.php          menu entry + page (auto-loaded by LibreNMS)
├── Http/Controllers/           API controller
├── Models/                     Rack, Server, Node
├── resources/views/            page UI (single Blade file: CSS + JS)
└── package/                    Composer package: API routes + DB migration
```

> Don't add other `.php` files to the top level of the plugin folder. LibreNMS treats every top-level
> PHP file as a plugin hook.

### API

All under `/plugin/RackBuilder/api/`, session-authenticated. Reading needs a login; everything
else needs the admin role.

| Method | Endpoint | Purpose |
|---|---|---|
| GET | `/racks` | List racks |
| GET | `/racks/{rack}/servers` | Rack with servers, nodes and device status |
| GET | `/racks/{rack}/status` | Status only (polled every 60 s) |
| POST / PUT / DELETE | `/racks`, `/racks/{rack}` | Create, change, delete a rack |
| POST / PUT / DELETE | `/servers`, `/servers/{server}` | Create, change or move, delete a server |
| POST / PUT / DELETE | `/nodes`, `/nodes/{node}` | Create, change, delete a node |
| GET | `/devices/search?q=` | Search LibreNMS devices to link |

### Status lights

| Condition | Light |
|---|---|
| No device linked | Grey outline |
| Device disabled or ignored | Black |
| Device down | Red |
| Up, uptime under 24 h | Yellow |
| Up, uptime 24 h or more | Green |

## Troubleshooting

| Symptom | Fix |
|---|---|
| Page loads but shows nothing, and the browser console shows `404` on `/plugin/RackBuilder/api/...` | Run the installer again. It restarts PHP-FPM, which may still be holding old files. |
| The installer warns that no PHP-FPM service was found | Restart PHP-FPM, or your web server if it runs PHP itself, by hand. |
| `500` errors | `grep -iE 'error\|exception' /opt/librenms/logs/librenms.log \| grep -v device:poll \| tail` |
| `daily.sh` says *"Please commit your changes or stash them"* | An old manual install edited `bootstrap/providers.php`. Run the installer to clean it up. |
| Menu entry missing | It's shown to admins only. Also check **Overview → Plugins → Plugin Admin** that RackBuilder is enabled. |

---

This plugin was written with AI assistance.
