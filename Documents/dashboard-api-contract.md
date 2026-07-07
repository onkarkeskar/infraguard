# InfraGuard Dashboard API Contract — v1 (for review)

**Status:** design only. No backend code. No changes to existing modules.
These are **new, additive** admin/dashboard endpoints served under an `/api/v1`
prefix. The agent-facing endpoints (`/register`, `/report`, `/commands`, `/ack`)
are **unchanged** and unaffected.

---

## 0. Conventions

**Base path.** All dashboard endpoints live under `/api/v1/...` so they never
collide with the unprefixed agent endpoints. Note `GET /api/v1/commands`
(admin, fleet-wide) is distinct from the agent's `GET /commands` (device-scoped,
token-identified).

**Authentication (reuses the existing scheme).** Every endpoint below requires:

```
Authorization: Bearer <token>
```

The token is validated with the **same** Bearer + SHA-256 hashed-lookup
mechanism the server already uses for devices (`app/security.py`). The only
addition an implementation needs is an admin/user token store distinct from
device tokens — flagged here, not built.

Missing/invalid token → `401`:

```json
{ "status": "error", "error_code": "unauthorized", "message": "Invalid or missing token" }
```

**Roles (proposed).** `admin` (full), `operator` (read + raise/approve actions),
`viewer` (read-only). Role enforcement is a design note for review.

**List envelope.** All list endpoints share:

```json
{ "items": [], "page": 1, "page_size": 25, "total": 0 }
```

Common query params: `page` (default 1), `page_size` (default 25, max 100),
`search`, plus per-endpoint filters. Timestamps are ISO-8601 UTC.

**Error shape (matches existing server).**

```json
{ "status": "error", "error_code": "not_found", "message": "Device not found" }
```

**Backing store per group** (against Module 2's tables):

| Group | Backed by | Ready? |
|---|---|---|
| Auth | *(new admin token store)* | ⚠ needs user tokens |
| Summary | devices, health_reports, commands | ✅ |
| Device Inventory | devices, health_reports | ✅ |
| Device Details | health_reports, usb_events, driver_updates | ✅ |
| Alerts | *(no alerts table yet)* | ⚠ needs alerts store |
| Reports | *(no report_jobs / generation yet)* | ⚠ needs reports store |
| Remote Actions | commands, driver_updates | ✅ |

---

## 1. Authentication (bridge to existing scheme)

### `POST /api/v1/auth/login`
Issues an admin token using the same token utilities as device registration.

Request:
```json
{ "username": "admin", "password": "••••••••" }
```
Response `200`:
```json
{
  "status": "ok",
  "token": "b7c1e2...opaque",
  "user": { "username": "admin", "role": "admin", "display_name": "IT Administrator" }
}
```
`401` on bad credentials.

### `GET /api/v1/auth/me`
Response `200`:
```json
{ "username": "admin", "role": "admin", "display_name": "IT Administrator" }
```

### `POST /api/v1/auth/logout`
Invalidates the current token. Response `200`: `{ "status": "ok" }`.

---

## 2. Dashboard Summary

### `GET /api/v1/summary`
Fleet KPIs for the Dashboard page. No request body.

Response `200`:
```json
{
  "devices":   { "total": 128, "online": 119, "offline": 9 },
  "alerts":    { "open": 6, "critical": 2 },
  "updates":   { "pending_total": 342, "failed_total": 11 },
  "compliance":{ "compliant": 111, "non_compliant": 17, "percent": 86.7 },
  "generated_at": "2026-07-06T09:15:00Z"
}
```

### `GET /api/v1/summary/health-trend`
Time series for dashboard charts. Query: `range=24h|7d|30d` (default `7d`).

Response `200`:
```json
{
  "range": "7d",
  "points": [
    { "t": "2026-06-30T00:00:00Z", "avg_cpu": 21.4, "avg_ram": 58.0, "online": 115 },
    { "t": "2026-07-01T00:00:00Z", "avg_cpu": 23.1, "avg_ram": 60.2, "online": 118 }
  ]
}
```

---

## 3. Device Inventory

### `GET /api/v1/devices`
Paginated device list for the Devices page.
Query: `search` (hostname/user/IP), `status=online|offline`, `compliance=compliant|non_compliant`, `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    {
      "device_id": 42,
      "hostname": "HR-LAPTOP-07",
      "logged_in_user": "CORP\\jsmith",
      "ip_address": "10.20.1.45",
      "mac_address": "AA-BB-CC-DD-EE-FF",
      "os_name": "Windows 11 Pro",
      "status": "online",
      "last_seen": "2026-07-06T09:12:00Z",
      "cpu_percent": 23.5,
      "ram_percent": 61.0,
      "disk_free_percent": 18.0,
      "open_alerts": 1,
      "compliance_status": "compliant"
    }
  ],
  "page": 1, "page_size": 25, "total": 128
}
```

---

## 4. Device Details

### `GET /api/v1/devices/{device_id}`
Full detail for one device (asset + latest snapshot).

Response `200`:
```json
{
  "device_id": 42,
  "hostname": "HR-LAPTOP-07",
  "logged_in_user": "CORP\\jsmith",
  "ip_address": "10.20.1.45",
  "mac_address": "AA-BB-CC-DD-EE-FF",
  "os_name": "Windows 11 Pro",
  "os_build": "22631",
  "domain": "CORP",
  "agent_version": "1.0.0",
  "status": "online",
  "first_seen": "2026-05-01T08:00:00Z",
  "last_seen": "2026-07-06T09:12:00Z",
  "latest_health": {
    "recorded_at": "2026-07-06T09:12:00Z",
    "cpu_percent": 23.5, "ram_percent": 61.0,
    "ram_total_gb": 16.0, "ram_used_gb": 9.8, "uptime_seconds": 187432
  },
  "disks": [
    { "drive_letter": "C:", "total_gb": 237.0, "free_gb": 44.0, "used_percent": 81.0, "smart_status": "Healthy" }
  ],
  "security": { "defender_enabled": true, "realtime_protection": true, "last_scan_result": "clean", "threats_found": 0 },
  "updates": { "pending_count": 3, "failed_count": 0, "compliance_status": "compliant" }
}
```
`404` if unknown device.

### `GET /api/v1/devices/{device_id}/health`
Health history (time series). Query: `from`, `to` (ISO), `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    { "recorded_at": "2026-07-06T09:12:00Z", "cpu_percent": 23.5, "ram_percent": 61.0, "uptime_seconds": 187432 }
  ],
  "page": 1, "page_size": 25, "total": 96
}
```

### `GET /api/v1/devices/{device_id}/usb-events`
USB audit trail for the device. Query: `from`, `to`, `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    {
      "id": 553, "usb_device_name": "SanDisk Ultra", "manufacturer": "SanDisk",
      "vendor_id": "0781", "product_id": "5567", "serial_number": "4C530001120607118200",
      "connected_time": "2026-07-06T08:20:11Z", "disconnected_time": null,
      "logged_in_user": "CORP\\jsmith"
    }
  ],
  "page": 1, "page_size": 25, "total": 12
}
```

### `GET /api/v1/devices/{device_id}/drivers`
Driver inventory plus driver-update workflow state (feeds the approval UI).

Response `200`:
```json
{
  "updates": [
    {
      "id": 9, "title": "Intel(R) UHD Graphics", "driver_manufacturer": "Intel",
      "update_id": "8a1f...", "workflow_state": "check", "requires_approval": true,
      "rollback_ref": null, "updated_at": "2026-07-06T09:12:00Z"
    }
  ]
}
```
`workflow_state` ∈ `check | pending_approval | approved | installing | success | failed | rollback_ready | rolled_back`.

---

## 5. Alerts

> ⚠ **Dependency:** Module 2 has no `alerts` table. Implementing this group
> requires an alerts store (or deriving alerts from `health_reports`/`security`).

### `GET /api/v1/alerts`
Query: `severity=info|warning|critical`, `status=open|acknowledged|resolved`, `device_id`, `from`, `to`, `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    {
      "id": 1201, "device_id": 42, "hostname": "HR-LAPTOP-07",
      "alert_type": "low_disk", "severity": "warning",
      "message": "Drive C: free space at 8%.",
      "status": "open", "created_at": "2026-07-06T07:45:00Z"
    }
  ],
  "page": 1, "page_size": 25, "total": 6
}
```
`alert_type` ∈ `low_disk | malware | critical_health`.

### `GET /api/v1/alerts/{alert_id}`
Response `200`: single alert object (as above) plus `resolved_at`, `resolved_by`.

### `PATCH /api/v1/alerts/{alert_id}`
Acknowledge or resolve an alert.

Request:
```json
{ "status": "resolved", "note": "Freed space; cleanup scheduled." }
```
Response `200`:
```json
{ "status": "ok", "id": 1201, "new_status": "resolved" }
```

---

## 6. Reports

> ⚠ **Dependency:** report generation and a `report_jobs` store are a later
> module. Endpoints are defined here so the UI contract is stable.

### `GET /api/v1/reports`
List generated/requested reports. Query: `type=daily|monthly`, `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    {
      "id": 30, "type": "daily", "format": "pdf",
      "period_start": "2026-07-05T00:00:00Z", "period_end": "2026-07-05T23:59:59Z",
      "status": "ready", "generated_at": "2026-07-06T00:05:00Z",
      "download_url": "/api/v1/reports/30/download"
    }
  ],
  "page": 1, "page_size": 25, "total": 30
}
```
`status` ∈ `queued | generating | ready | failed`.

### `POST /api/v1/reports`
Request generation of a new report.

Request:
```json
{ "type": "monthly", "format": "excel", "period_start": "2026-06-01", "period_end": "2026-06-30" }
```
Response `202` (accepted, async):
```json
{ "status": "ok", "id": 31, "state": "queued" }
```

### `GET /api/v1/reports/{report_id}`
Response `200`: the report object (as in the list), including live `status`.

### `GET /api/v1/reports/{report_id}/download`
Returns the file. Response `200` with binary body and
`Content-Type: application/pdf` or
`application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`.
`409` if the report is not yet `ready`.

---

## 7. Remote Actions

Maps directly onto the existing `commands` table and driver workflow — **no
schema change**. The dashboard *creates and approves* actions; the agent
continues to pull approved commands via `GET /commands` and report via `POST /ack`.
Safety model is preserved: the agent only ever executes **approved** commands.

### `GET /api/v1/commands`
List actions across the fleet (or one device). Query: `device_id`, `status`, `type`, `page`, `page_size`.

Response `200`:
```json
{
  "items": [
    {
      "id": 77, "device_id": 42, "type": "usb_storage_disable", "parameters": null,
      "status": "completed", "approved_by": "admin",
      "created_at": "2026-07-06T08:00:00Z", "sent_at": "2026-07-06T08:05:00Z",
      "completed_at": "2026-07-06T08:06:12Z",
      "result": { "status": "success", "message": "USB mass storage disabled." }
    }
  ],
  "page": 1, "page_size": 25, "total": 40
}
```
`type` ∈ `temp_cleanup | usb_storage_disable | usb_storage_enable | driver_install | driver_rollback`.
`status` ∈ `pending_approval | approved | sent | completed | failed | rejected`.

### `POST /api/v1/commands`
Raise a new action. Created as `pending_approval` (not dispatched yet).

Request:
```json
{ "device_id": 42, "type": "temp_cleanup", "parameters": null }
```
`driver_install` example:
```json
{ "device_id": 42, "type": "driver_install",
  "parameters": { "infPath": "\\\\share\\drivers\\intel\\igfx.inf", "currentInf": "oem23.inf" } }
```
Response `201`:
```json
{ "status": "ok", "id": 78, "state": "pending_approval" }
```

### `POST /api/v1/commands/{command_id}/approve`
Approve a pending action so the agent picks it up on its next poll.

Request (optional):
```json
{ "note": "Approved by night-shift IT." }
```
Response `200`:
```json
{ "status": "ok", "id": 78, "state": "approved" }
```

### `POST /api/v1/commands/{command_id}/reject`
Response `200`:
```json
{ "status": "ok", "id": 78, "state": "rejected" }
```

### `GET /api/v1/commands/{command_id}`
Response `200`: single command object (as in the list) with latest `result`.

### Driver-update actions (thin wrappers over the workflow)

### `POST /api/v1/devices/{device_id}/driver-updates/{driver_update_id}/approve`
Advances the driver update to `approved` and creates a `driver_install` command
(pending the same approval rules). Response `200`:
```json
{ "status": "ok", "driver_update_id": 9, "workflow_state": "approved", "command_id": 79 }
```

### `POST /api/v1/devices/{device_id}/driver-updates/{driver_update_id}/reject`
Response `200`: `{ "status": "ok", "driver_update_id": 9, "workflow_state": "rejected" }`.

### `POST /api/v1/devices/{device_id}/driver-updates/{driver_update_id}/rollback`
Creates a `driver_rollback` command when `rollback_ready`. Response `200`:
```json
{ "status": "ok", "driver_update_id": 9, "command_id": 80, "workflow_state": "rollback_ready" }
```

---

## 8. Endpoint index (quick reference)

| # | Method | URL | Group |
|---|---|---|---|
| 1 | POST | /api/v1/auth/login | Auth |
| 2 | GET | /api/v1/auth/me | Auth |
| 3 | POST | /api/v1/auth/logout | Auth |
| 4 | GET | /api/v1/summary | Summary |
| 5 | GET | /api/v1/summary/health-trend | Summary |
| 6 | GET | /api/v1/devices | Inventory |
| 7 | GET | /api/v1/devices/{id} | Details |
| 8 | GET | /api/v1/devices/{id}/health | Details |
| 9 | GET | /api/v1/devices/{id}/usb-events | Details |
| 10 | GET | /api/v1/devices/{id}/drivers | Details |
| 11 | GET | /api/v1/alerts | Alerts |
| 12 | GET | /api/v1/alerts/{id} | Alerts |
| 13 | PATCH | /api/v1/alerts/{id} | Alerts |
| 14 | GET | /api/v1/reports | Reports |
| 15 | POST | /api/v1/reports | Reports |
| 16 | GET | /api/v1/reports/{id} | Reports |
| 17 | GET | /api/v1/reports/{id}/download | Reports |
| 18 | GET | /api/v1/commands | Remote Actions |
| 19 | POST | /api/v1/commands | Remote Actions |
| 20 | POST | /api/v1/commands/{id}/approve | Remote Actions |
| 21 | POST | /api/v1/commands/{id}/reject | Remote Actions |
| 22 | GET | /api/v1/commands/{id} | Remote Actions |
| 23 | POST | /api/v1/devices/{id}/driver-updates/{duid}/approve | Remote Actions |
| 24 | POST | /api/v1/devices/{id}/driver-updates/{duid}/reject | Remote Actions |
| 25 | POST | /api/v1/devices/{id}/driver-updates/{duid}/rollback | Remote Actions |

---

## 9. Open questions for review

1. **Auth model** — confirm dashboard admins get their own token store (reusing
   the existing hashing/dependency), separate from device tokens. Or integrate
   with Active Directory as the FRS envisioned?
2. **Alerts source** — add a dedicated `alerts` table, or derive alerts on the
   fly from `health_reports` + `security`? This decides whether `/alerts`
   supports acknowledge/resolve state.
3. **Reports** — confirm async generation (`202` + poll) vs. synchronous
   generate-and-download, and where files are stored.
4. **Roles** — confirm the `admin/operator/viewer` split and which groups each
   role may write (especially Remote Actions approval).
5. **Pagination defaults** — confirm `page_size` default (25) and max (100).
