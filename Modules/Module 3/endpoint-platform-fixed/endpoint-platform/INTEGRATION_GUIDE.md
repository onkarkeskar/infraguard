# Module 3 — Agent ↔ Server Integration Guide

This connects the Windows **Agent** (Module 1) to the **Server** (Module 2).
Only integration changes were made — no redesign of either module.

> **HTTP vs HTTPS:** the server runs **HTTP** when started from source. For
> local testing set the agent's `baseUrl` to `http://...`. Production uses
> `https://`. (TLS is added in the deployment module.)

---

## Part A — What changed in this module

**Agent (Module 1)** — `agent-config.json`, `Collectors.ps1`, `ApiClient.ps1`, `Invoke-Agent.ps1`
- Endpoint paths repointed to the server contract: `/register`, `/report`, `/commands`, `/ack`.
- Asset inventory now also collects **MAC Address**.
- Enrollment now sends `os_version` and `mac_address`.
- USB events are now sent **inside** the `/report` payload (one round trip).
- Command results are sent to `/ack` with `command_id` in the body.

**Server (Module 2)** — `device.py`, `schemas/__init__.py`, `ingest.py`, `register.py`, `database.py`
- One **additive** nullable column `devices.mac_address` + a safe, idempotent
  auto-migration so your existing database gains the column on next startup
  without being deleted. Nothing else changed.

---

## Part B — Folder structure (both modules)

```
project-root/
├── agent/                       # Module 1 (runs on each Windows PC)
│   ├── agent-config.json        # paths now point at the server contract
│   ├── Invoke-Agent.ps1
│   ├── Register-AgentTask.ps1
│   ├── lib/
│   │   ├── Common.ps1
│   │   ├── ApiClient.ps1
│   │   └── OfflineQueue.ps1
│   ├── collectors/Collectors.ps1
│   └── actions/Actions.ps1
│
└── server/                      # Module 2 (the central server)
    ├── run_server.py
    ├── requirements.txt
    ├── server.spec
    └── app/
        ├── main.py
        ├── config.py
        ├── database.py          # + additive auto-migration
        ├── logging_config.py
        ├── security.py
        ├── models/              # device.py now has mac_address
        ├── schemas/
        ├── services/
        └── api/routes/          # register, report, commands, ack
```

---

## Part C — Startup guide

### 1. Start the server (machine A, or same machine for testing)

```powershell
cd server
.\.venv\Scripts\Activate.ps1        # if you made a venv in Module 2
python run_server.py
```

On startup the auto-migration adds `mac_address` to your existing database.
Confirm the column exists:

```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print([r[1] for r in c.execute('PRAGMA table_info(devices)')])"
```

You should see `mac_address` in the list.

### 2. Point the agent at the server

Edit `agent\agent-config.json` → `server.baseUrl`:

- Same machine for testing: `"http://localhost:8443"`
- Separate test PC: `"http://<server-ip>:8443"` (and allow inbound 8443 on the server's firewall)

If you set an enrollment secret on the server, also set it on the agent side via
the `X-Enroll-Secret` header (left unset = open enrollment, fine for testing).

### 3. Run the agent once (on the client PC, elevated PowerShell)

```powershell
cd agent
powershell -ExecutionPolicy Bypass -File .\Invoke-Agent.ps1
```

First run will **enroll** (creating a token), then immediately send its first
**report**. Watch the agent log:

```powershell
Get-Content C:\ProgramData\EndpointAgent\logs\agent-*.log -Tail 30
```

Look for: `Enrolled successfully as device_id=...` then `Telemetry report delivered.`

### 4. (Optional) Schedule it to run every 15 minutes

```powershell
.\Register-AgentTask.ps1
```

---

## Part D — Testing guide

### Test 1 — Registration works
After step C-3, check the server database:

```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print(list(c.execute('SELECT id, hostname, ip_address, mac_address, os_name FROM devices')))"
```
**Pass:** a row exists for the client PC, with `ip_address`, `mac_address`, and `os_name` populated.

### Test 2 — Reports are saved (all required fields)
```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print(list(c.execute('SELECT id, device_id, cpu_percent, ram_percent, uptime_seconds FROM health_reports ORDER BY id DESC LIMIT 1')))"
```
**Pass:** the latest report shows CPU/RAM/uptime. The JSON columns (`disks`,
`security`, `updates`, `event_errors`) and the `usb_events` table are populated
when present on the machine.

Check USB and driver tables too:
```powershell
python -c "import sqlite3; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); print('usb:', list(c.execute('SELECT count(*) FROM usb_events'))); print('drivers:', list(c.execute('SELECT count(*) FROM driver_updates')))"
```

### Test 3 — Defender / Update / Event data lands
```powershell
python -c "import sqlite3,json; c=sqlite3.connect(r'C:\ProgramData\EndpointServer\data\endpoint.db'); row=list(c.execute('SELECT security, updates, event_errors FROM health_reports ORDER BY id DESC LIMIT 1'))[0]; print('security:', row[0]); print('updates:', row[1]); print('events:', (row[2] or '')[:120])"
```
**Pass:** `security` shows Defender status, `updates` shows pending/failed counts.

### Test 4 — Offline queue + automatic resend (the key resilience test)
1. **Stop the server** (Ctrl+C in the server window).
2. **Run the agent** once: `powershell -ExecutionPolicy Bypass -File .\Invoke-Agent.ps1`
   - Agent log shows: `Server unavailable - cached 'report' to offline queue`.
   - Confirm a cached file exists:
     ```powershell
     dir C:\ProgramData\EndpointAgent\queue
     ```
3. **Start the server again:** `python run_server.py`
4. **Run the agent** once more.
   - Agent log shows: `Flushing N cached item(s)...` then `Delivered N cached item(s)`.
   - The queue folder is now empty:
     ```powershell
     dir C:\ProgramData\EndpointAgent\queue
     ```
5. Confirm the previously-queued report is now in the database (Test 2 count goes up).

**Pass:** queued reports upload automatically once the server returns, with no data lost.

### Test 5 — Authentication is enforced
A report without a token must be rejected:
```powershell
try {
  Invoke-RestMethod -Method Post -Uri http://localhost:8443/report -ContentType application/json -Body '{}'
} catch { "Rejected as expected: $($_.Exception.Response.StatusCode.value__)" }
```
**Pass:** prints `Rejected as expected: 401`.

---

## Part E — Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Agent log: `Enrollment failed` | Wrong `baseUrl`, server down, or firewall | Verify `baseUrl`; confirm `/health` reachable from the PC; allow inbound 8443 |
| Agent connects but every call is 401 after enrolling | Stale token in agent state | Delete `C:\ProgramData\EndpointAgent\state.json` and re-run (it re-enrolls) |
| `mac_address` missing from devices table | DB created before this module and server not restarted | Restart the server once; the auto-migration adds the column |
| Agent log shows queue filling but never flushing | Server still unreachable | Fix connectivity; the next successful run flushes automatically |
| Report rejected `422` | Body/content-type issue (manual tests only) | The agent sends correct JSON; for manual curl tests include `Content-Type: application/json` |
| `https` test fails locally | Server runs HTTP from source | Use `http://` in `baseUrl` for local testing |
| USB/driver tables empty | No USB inserted / no pending driver updates on the test PC | Insert a USB stick and re-run; these tables populate only when there's activity |
