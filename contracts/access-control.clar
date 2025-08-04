;; Access Control Management Contract
;; Manages public access to government information while protecting sensitive data

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-ACCESS-DENIED (err u201))
(define-constant ERR-INVALID-PERMISSION (err u202))
(define-constant ERR-ACCESS-EXPIRED (err u203))
(define-constant ERR-PRINCIPAL-NOT-FOUND (err u204))

;; Permission types
(define-constant PERMISSION-READ u1)
(define-constant PERMISSION-WRITE u2)
(define-constant PERMISSION-ADMIN u3)

;; Access control entries
(define-map access-control
  { principal: principal, resource: (string-ascii 64) }
  {
    permissions: uint,
    granted-at: uint,
    granted-by: principal,
    expires-at: (optional uint),
    active: bool
  }
)

;; Role-based access
(define-map user-roles
  { user: principal }
  {
    role: (string-ascii 32),
    assigned-at: uint,
    assigned-by: principal,
    active: bool
  }
)

;; Role permissions
(define-map role-permissions
  { role: (string-ascii 32) }
  {
    default-permissions: uint,
    can-grant-access: bool,
    max-access-duration: (optional uint)
  }
)

;; Contract administrator
(define-data-var contract-admin principal tx-sender)

;; Public access tracking
(define-map public-access-log
  { resource: (string-ascii 64), accessor: principal, access-time: uint }
  {
    access-type: (string-ascii 16),
    success: bool,
    reason: (optional (string-utf8 128))
  }
)

;; Grant access to a resource
(define-public (grant-access (user principal) (resource (string-ascii 64)) (permission-type (string-ascii 16)) (duration-blocks (optional uint)))
  (let ((permission-level (get-permission-level permission-type))
        (expires-at (match duration-blocks
                      blocks (some (+ block-height blocks))
                      none)))
    (begin
      (asserts! (can-grant-access tx-sender resource permission-level) ERR-NOT-AUTHORIZED)
      (asserts! (> permission-level u0) ERR-INVALID-PERMISSION)

      (map-set access-control
        { principal: user, resource: resource }
        {
          permissions: permission-level,
          granted-at: block-height,
          granted-by: tx-sender,
          expires-at: expires-at,
          active: true
        }
      )

      (ok true)
    )
  )
)

;; Revoke access to a resource
(define-public (revoke-access (user principal) (resource (string-ascii 64)))
  (let ((access-entry (unwrap! (map-get? access-control { principal: user, resource: resource }) ERR-PRINCIPAL-NOT-FOUND)))
    (begin
      (asserts! (can-revoke-access tx-sender user resource) ERR-NOT-AUTHORIZED)

      (map-set access-control
        { principal: user, resource: resource }
        (merge access-entry { active: false })
      )

      (ok true)
    )
  )
)

;; Check if user has access to resource
(define-read-only (has-access (user principal) (resource (string-ascii 64)) (required-permission uint))
  (match (map-get? access-control { principal: user, resource: resource })
    access-entry (and (get active access-entry)
                      (>= (get permissions access-entry) required-permission)
                      (is-access-valid access-entry))
    (has-role-access user required-permission)
  )
)

;; Check if access is still valid (not expired)
(define-private (is-access-valid (access-entry { permissions: uint, granted-at: uint, granted-by: principal, expires-at: (optional uint), active: bool }))
  (match (get expires-at access-entry)
    expiry (< block-height expiry)
    true
  )
)

;; Log access attempt
(define-public (log-access (resource (string-ascii 64)) (access-type (string-ascii 16)))
  (let ((has-permission (has-access tx-sender resource PERMISSION-READ)))
    (begin
      (map-set public-access-log
        { resource: resource, accessor: tx-sender, access-time: block-height }
        {
          access-type: access-type,
          success: has-permission,
          reason: (if has-permission none (some u"Access denied"))
        }
      )

      (if has-permission
        (ok true)
        ERR-ACCESS-DENIED)
    )
  )
)

;; Role management
(define-public (assign-role (user principal) (role (string-ascii 32)))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-NOT-AUTHORIZED)

    (map-set user-roles
      { user: user }
      {
        role: role,
        assigned-at: block-height,
        assigned-by: tx-sender,
        active: true
      }
    )

    (ok true)
  )
)

;; Create role with permissions
(define-public (create-role (role (string-ascii 32)) (default-permissions uint) (can-grant bool) (max-duration (optional uint)))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-NOT-AUTHORIZED)

    (map-set role-permissions
      { role: role }
      {
        default-permissions: default-permissions,
        can-grant-access: can-grant,
        max-access-duration: max-duration
      }
    )

    (ok true)
  )
)

;; Helper functions
(define-private (get-permission-level (permission-type (string-ascii 16)))
  (if (is-eq permission-type "read")
    PERMISSION-READ
    (if (is-eq permission-type "write")
      PERMISSION-WRITE
      (if (is-eq permission-type "admin")
        PERMISSION-ADMIN
        u0)))
)

(define-private (can-grant-access (granter principal) (resource (string-ascii 64)) (permission-level uint))
  (or (is-eq granter (var-get contract-admin))
      (has-access granter resource PERMISSION-ADMIN)
      (has-role-grant-permission granter))
)

(define-private (can-revoke-access (revoker principal) (user principal) (resource (string-ascii 64)))
  (or (is-eq revoker (var-get contract-admin))
      (has-access revoker resource PERMISSION-ADMIN)
      (match (map-get? access-control { principal: user, resource: resource })
        access-entry (is-eq revoker (get granted-by access-entry))
        false))
)

(define-private (has-role-access (user principal) (required-permission uint))
  (match (map-get? user-roles { user: user })
    user-role (if (get active user-role)
                (match (map-get? role-permissions { role: (get role user-role) })
                  role-perms (>= (get default-permissions role-perms) required-permission)
                  false)
                false)
    false)
)

(define-private (has-role-grant-permission (user principal))
  (match (map-get? user-roles { user: user })
    user-role (if (get active user-role)
                (match (map-get? role-permissions { role: (get role user-role) })
                  role-perms (get can-grant-access role-perms)
                  false)
                false)
    false)
)

;; Read-only functions
(define-read-only (get-access-info (user principal) (resource (string-ascii 64)))
  (map-get? access-control { principal: user, resource: resource })
)

(define-read-only (get-user-role (user principal))
  (map-get? user-roles { user: user })
)

(define-read-only (get-role-permissions (role (string-ascii 32)))
  (map-get? role-permissions { role: role })
)

;; Admin functions
(define-public (set-contract-admin (new-admin principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-admin)) ERR-NOT-AUTHORIZED)
    (var-set contract-admin new-admin)
    (ok true)
  )
)
