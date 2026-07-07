# InfraGuard — Admin Authentication Module (Design)

**Status:** design only. No code. Awaiting approval before implementation.

**Constraints honored:**
- Reuses the existing **opaque Bearer token** architecture (`secrets.token_urlsafe` +
  SHA-256 hashed storage + `Authorization: Bearer` header).
- **No JWT.**
- **Device authentication is untouched** — admin auth lives in separate tables
  with a separate dependency; the two never share a lookup path.

---

## 0. Reuse map (what's borrowed vs. new)

| Concern | Existing (device) | Admin module |
|---|---|---|
| Token format | opaque `token_urlsafe(32)` | **reuse** `generate_token()` |
| Token storage | SHA-256 hash on `devices.token_hash` | **reuse** `hash_token()`, but stored in a new `admin_sessions` table |
| Transport | `Authorization: Bearer <token>` | **reuse** identical header + 401 shape |
| Resolver | `get_current_device()` | **new** `get_current_admin()` (parallel, isolated) |
| Audit | `audit_logs` table | **reuse** (actor = username) |
| Credential store | none (devices enroll by hostname) | **new** `admin_users` (password-based) |
| Password hashing | n/a | **new** bcrypt/Argon2 (see §4) |

**Isolation guarantee.** A token presented to an admin endpoint is looked up
**only** in `admin_sessions`; a device token is looked up **only** in `devices`.
Different tables, different dependencies — no collision, and compromise of one
domain does not authenticate the other.

**Why a session table instead of one token column (like devices)?** A device
has a single long-lived token. A human needs multiple concurrent sessions
(laptop + desktop), expiry, logout (revocation), and rotation. Those require a
per-session row. The *architecture* (opaque token, store only its hash) is
identical; the shape differs to support human session lifecycle.

---

## 1. Admin database schema

Two new tables. No change to any existing table.

### `admin_users` — credential + identity store

| Column | Type | Notes |
|---|---|---|
| id | INTEGER PK | |
| username | TEXT, unique, indexed | login identifier |
| password_hash | TEXT | full encoded KDF string (algorithm + salt + cost); see §4 |
| display_name | TEXT | e.g. "IT Administrator" |
| role | TEXT | `admin` \| `operator` \| `viewer` |
| is_active | BOOLEAN, default true | disable without deleting |
| failed_attempts | INTEGER, default 0 | for lockout |
| locked_until | DATETIME, nullable | set when lockout threshold hit |
| last_login_at | DATETIME, nullable | |
| password_changed_at | DATETIME | used to force re-login after change |
| created_at | DATETIME | |

### `admin_sessions` — the opaque token store (one row per active login)

| Column | Type | Notes |
|---|---|---|
| id | INTEGER PK | |
| admin_user_id | INTEGER FK → admin_users.id (ON DELETE CASCADE) | |
| token_hash | TEXT, unique, indexed | **SHA-256 of the session token** (never the plaintext) |
| created_at | DATETIME | issue time |
| expires_at | DATETIME, indexed | absolute expiry (§3) |
| last_used_at | DATETIME | drives idle timeout (§3) |
| revoked | BOOLEAN, default false | set on logout / forced revoke |
| source_ip | TEXT, nullable | audit only |
| user_agent | TEXT, nullable | audit only |

Indexes on `token_hash` (unique) and `expires_at` (cleanup). Passwords are never
stored anywhere in plaintext; session tokens are never stored in plaintext.

---

## 2. Authentication flow

```
  LOGIN
  ┌──────────┐   POST /auth/login {username,password}
  │  Admin   │ ─────────────────────────────────────────►  ┌───────────────┐
  │ (browser)│                                              │    Server     │
  └──────────┘                                              │ 1 find user   │
                                                            │ 2 verify pw   │ (bcrypt/argon2)
                                                            │   (always run │
                                                            │    KDF to     │
                                                            │    avoid      │
                                                            │    timing/enum│
                                                            │    leak)      │
                                                            │ 3 checks:     │
                                                            │   active?     │
                                                            │   not locked? │
                                                            │ 4 make opaque │ token_urlsafe(32)
                                                            │   token       │
                                                            │ 5 store       │ admin_sessions(hash,exp)
                                                            │ 6 audit_login │
                          {token, expires_at, user}  ◄──────┤ 7 return once │
                                                            └───────────────┘

  AUTHENTICATED REQUEST
  ┌──────────┐  GET /api/v1/... , Authorization: Bearer <token>
  │  Admin   │ ─────────────────────────────────────────►  get_current_admin():
  └──────────┘                                               • hash token (SHA-256)
                                                             • find admin_sessions by hash
                                                             • require: not revoked,
                                                               expires_at > now
                                                             • join admin_users: is_active
                                                             • bump last_used_at
                                                             → returns AdminPrincipal(role)
                                                             else → 401

  LOGOUT
  ┌──────────┐  POST /auth/logout , Bearer <token>
  │  Admin   │ ─────────────────────────────────────────►  mark that session revoked=true
  └──────────┘                          {status: ok}  ◄──── audit_logout
```

Failed login → increment `failed_attempts`; at threshold set `locked_until`.
Successful login → reset `failed_attempts`, set `last_login_at`. Responses are
**generic** ("Invalid username or password") to avoid revealing which field was wrong.

---

## 3. Token lifecycle

| Stage | Design |
|---|---|
| **Create** | At login: opaque 256-bit token via `generate_token()`. Returned to the client exactly once. |
| **Store** | Only `SHA-256(token)` in `admin_sessions.token_hash`. Plaintext never persisted or logged. |
| **Use** | Sent as `Authorization: Bearer <token>` on every request; resolved by hash lookup. |
| **Expire** | Two bounds: an **absolute lifetime** (`expires_at`, e.g. 8h from issue) and an **idle timeout** (e.g. 30 min since `last_used_at`). Both configurable. Recommended: sliding idle window, capped by the absolute lifetime. |
| **Rotate** | New login always issues a **new** token (no fixation). Optional: re-issue on privilege change. |
| **Revoke** | Logout revokes one session. "Revoke all" clears every session for a user (used on password change or suspected compromise). |
| **Cleanup** | Expired/revoked rows purged by a periodic job (or opportunistically at login). |

Session-per-login means multiple devices can be logged in independently and
revoked independently.

---

## 4. Password hashing approach

**Key distinction — two different hashing needs, two different algorithms:**

- **Session tokens** are high-entropy random values → **SHA-256 is correct**
  (fast is fine; there's nothing to brute-force). This is the existing
  `hash_token()`, reused unchanged.
- **Passwords** are low-entropy, human-chosen → **must NOT use SHA-256.** Use a
  slow, salted, memory-hard KDF.

**Recommendation:** **Argon2id** (via `argon2-cffi`) as first choice, or
**bcrypt** (via `passlib`) as the battle-tested alternative.

| Property | Design |
|---|---|
| Algorithm | Argon2id (preferred) or bcrypt |
| Salt | Unique per user, generated by the KDF, embedded in the stored string |
| Stored value | The **full encoded hash** (algorithm + params + salt + digest) in `password_hash` |
| Work factor | Tuned for ~200–500 ms/verify on the server; upgradeable over time |
| Verify | Constant-time comparison provided by the KDF library |
| Re-hash on login | If the stored hash uses outdated params, transparently re-hash with current params |
| Pepper (optional) | A server-side secret mixed in before hashing, kept outside the DB, for defense in depth |
| Policy | Minimum length (≥12), reject known-breached passwords (optional), no complexity theater |

Note: this KDF dependency (`argon2-cffi` or `passlib[bcrypt]`) is the one new
package the admin module adds; it does not affect the agent or device path.

---

## 5. Login endpoint

### `POST /api/v1/auth/login`

Request:
```json
{ "username": "admin", "password": "••••••••" }
```

Success `200`:
```json
{
  "status": "ok",
  "token": "opaque-session-token-returned-once",
  "expires_at": "2026-07-06T17:15:00Z",
  "user": { "username": "admin", "role": "admin", "display_name": "IT Administrator" }
}
```

Failure responses:
| Code | When | Body |
|---|---|---|
| 401 | wrong username or password | `{ "status":"error","error_code":"invalid_credentials","message":"Invalid username or password" }` |
| 403 | account disabled | `{ "status":"error","error_code":"account_disabled", ... }` |
| 423 | temporarily locked (too many attempts) | `{ "status":"error","error_code":"account_locked","message":"Try again later" }` |

Side effects: writes an `audit_logs` row (`action=admin_login`, `actor=username`,
`source_ip`). Rate-limited; lockout after N failed attempts.

---

## 6. Logout endpoint

### `POST /api/v1/auth/logout`
Requires `Authorization: Bearer <token>`. Revokes the current session.

Response `200`:
```json
{ "status": "ok" }
```

### `POST /api/v1/auth/logout-all` (optional)
Revokes **all** sessions for the current user (e.g. after password change).
Response `200`: `{ "status": "ok", "revoked_sessions": 3 }`.

Both write an `audit_logs` row (`action=admin_logout`). Logout is idempotent —
an already-revoked/expired token simply yields `200` (or `401` if unresolvable),
by design choice to confirm below.

---

## 7. Middleware / dependency design

Consistent with the existing code, this uses **FastAPI dependency injection**
(the same style as `get_current_device`), not ASGI middleware.

```
Request ─► get_current_admin (Depends)
              │  extract Bearer → SHA-256 → admin_sessions lookup
              │  validate: not revoked, not expired, user active
              │  update last_used_at
              ▼
         AdminPrincipal { user_id, username, role }
              │
              ├─► require_role("admin")      ─► 403 if role insufficient
              ├─► require_role("operator")   ─┐
              └─► require_role("viewer")      │  role-factory dependencies
                                              ▼  build on get_current_admin
                                         protected route handler
```

- **`get_current_admin`** — the parallel of `get_current_device`, but reads
  `admin_sessions`/`admin_users`. Returns a lightweight principal (never the raw
  password hash). Raises `401` on any failure.
- **`require_role(...)`** — a dependency *factory* layered on `get_current_admin`
  for role-based access (admin/operator/viewer). Raises `403` when the role is
  insufficient.
- **Isolation** — admin endpoints depend on `get_current_admin` only; device
  endpoints keep depending on `get_current_device` only. Neither dependency can
  return the other domain's principal.
- **Optional cross-cutting concerns** (last-used bump, audit) stay inside the
  dependency rather than global middleware, to keep the device path unaffected.

---

## 8. Security considerations

- **Transport:** admin auth assumes HTTPS in production (tokens must not travel in clear).
- **No enumeration/timing leak:** run the KDF even when the username is unknown; return a generic error.
- **Lockout + rate limit:** cap failed attempts per account and per IP.
- **Session fixation:** every login mints a fresh token; nothing is reused.
- **No token in logs/URLs:** tokens only in the `Authorization` header, never query strings.
- **Least exposure:** plaintext token returned once; only its hash persists.
- **Forced logout on password change:** revoke all sessions.
- **Cleanup:** purge expired/revoked sessions regularly.

---

## 9. Open questions for approval

1. **Session duration** — confirm absolute lifetime (proposed 8h) and idle
   timeout (proposed 30 min), and whether idle should slide.
2. **KDF choice** — Argon2id (`argon2-cffi`) vs bcrypt (`passlib`)?
3. **Roles at launch** — implement all three (admin/operator/viewer) now, or
   start with `admin` only and add the rest later?
4. **First admin bootstrap** — how is the initial admin created? (CLI/one-time
   setup command, an env-seeded default that must be changed on first login, or
   a protected setup endpoint?)
5. **Lockout policy** — threshold (e.g. 5 attempts) and lockout window (e.g. 15 min)?
6. **Logout of an already-invalid token** — return `200` (idempotent) or `401`?
