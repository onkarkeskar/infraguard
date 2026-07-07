# Module 2 — Server Startup Guide

A quick guide to running the Endpoint Management **Server** on a local machine
for development and testing. This describes the server exactly as built in
Module 2 — no code changes required.

> **Local testing note:** when run from source the server listens on plain
> **HTTP** at port **8443** (e.g. `http://localhost:8443`). TLS/HTTPS is added at
> deployment time, so for now use `http://`, not `https://`.

---

## 1. Prerequisites

- A Windows 10/11 machine (or any dev machine) with **Python 3.11+** installed.
- The Module 2 project folder (`server/`) unzipped somewhere you can write to.

Check Python:

```powershell
python --version
```

---

## 2. Install dependencies and run the server

From inside the `server/` folder:

```powershell
# 1. (Recommended) create and activate a virtual environment
python -m venv .venv
.\.venv\Scripts\Activate.ps1

# 2. Install the pinned dependencies
pip install -r requirements.txt

# 3. Start the server
python run_server.py
```

You should see log lines similar to:

```
... | INFO    | startup | Listening on https-capable host 0.0.0.0:8443
... | INFO    | app.main | Endpoint Management Server v1.0.0 started. Database: C:\ProgramData\EndpointServer\data\endpoint.db
```

Leave this window open — it is the running server. Press **Ctrl+C** to stop it.

---

## 3. Verify the APIs

Open a **second** PowerShell window (leave the server running in the first).

### 3a. Health check (liveness)

```powershell
Invoke-RestMethod http://localhost:8443/health
```

Expected:

```
status service                      version
------ -------                      -------
ok     Endpoint Management Server   1.0.0
```

### 3b. Interactive API docs

FastAPI auto-generates a documentation page. Open this in a browser:

```
http://localhost:8443/docs
```

You will see the four endpoints: `/register`, `/report`, `/commands`, `/ack`.

### 3c. Register a test device (gets a token)

```powershell
$body  = @{ hostname = "TEST-PC-01"; os_name = "Windows 11 Pro" } | ConvertTo-Json
$reg   = Invoke-RestMethod -Method Post -Uri http://localhost:8443/register `
            -ContentType "application/json" -Body $body
$reg
$token = $reg.device_token      # save the token for the next calls
```

Expected: a `device_id` and a long `device_token`.

### 3d. Send a report (uses the token)

```powershell
$report = @{
    reported_at = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    asset  = @{ hostname = "TEST-PC-01"; ip_address = "10.0.0.5" }
    health = @{ cpu_percent = 12.5; ram_percent = 47.0; uptime_seconds = 86400 }
} | ConvertTo-Json -Depth 6

Invoke-RestMethod -Method Post -Uri http://localhost:8443/report `
    -ContentType "application/json" `
    -Headers @{ Authorization = "Bearer $token" } -Body $report
```

Expected: `status = ok` and a `report_id`.

### 3e. Poll for commands

```powershell
Invoke-RestMethod -Method Get -Uri http://localhost:8443/commands `
    -Headers @{ Authorization = "Bearer $token" }
```

Expected: `status = ok` and an empty `commands` list (none have been approved yet
— command creation/approval comes in a later module).

> **curl alternative** (if you prefer): the same calls work with
> `curl http://localhost:8443/health` and
> `curl -X POST http://localhost:8443/register -H "Content-Type: application/json" -d "{\"hostname\":\"TEST-PC-01\"}"`.

---

## 4. Confirm the SQLite database was created

The database is created automatically on first startup.

**Windows location:**

```powershell
dir C:\ProgramData\EndpointServer\data
```

You should see three files (WAL mode creates the extra two):

```
endpoint.db
endpoint.db-wal
endpoint.db-shm
```

**List the tables** (optional, needs Python — already installed for dev):

```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print([r[0] for r in c.execute(\"select name from sqlite_master where type='table'\")])"
```

Expected (the six models):

```
['devices', 'health_reports', 'usb_events', 'driver_updates', 'audit_logs', 'commands']
```

**See your test device row:**

```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print(list(c.execute('select id, hostname, status from devices')))"
```

> The server **logs** live next to the data folder, at
> `C:\ProgramData\EndpointServer\logs\server.log` — useful for the troubleshooting below.

---

## 5. Common troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `ModuleNotFoundError: No module named 'fastapi'` | Dependencies not installed, or venv not active | Re-run `pip install -r requirements.txt` inside the activated venv |
| `[Errno 10048] address already in use` on startup | Port 8443 is taken | Stop the other process, or change the port: set `ENDPOINT_SERVER_PORT=9443` then restart |
| `PermissionError` creating `C:\ProgramData\EndpointServer` | Account can't write to ProgramData | Run the terminal **as Administrator**, or point data elsewhere: set `ENDPOINT_SERVER_DATA_DIR=C:\EndpointServerData` |
| `401 Unauthorized` on `/report`, `/commands`, `/ack` | Missing or wrong Bearer token | Register again (3c) and reuse the returned token in the `Authorization` header |
| `403 Invalid enrollment secret` on `/register` | An enrollment secret is configured | Add header `X-Enroll-Secret: <value>`, or leave the secret unset for local testing |
| `422 Unprocessable Entity` | Body not JSON / missing content type | Ensure `-ContentType "application/json"` and valid JSON |
| Browser can't reach `https://localhost:8443` | Server runs **HTTP** from source | Use `http://localhost:8443` (TLS is added at deployment) |
| Tables/DB file don't appear | Server failed to finish startup | Check `logs\server.log` for the actual error; tables are created on a clean startup |
| Remote agent/PC can't connect | Windows Firewall blocking inbound | Allow inbound TCP on the server's port for the test machines |

---

## 6. Stopping the server

In the server window, press **Ctrl+C**. The SQLite database and logs persist
between runs, so your test device and reports will still be there next time.
