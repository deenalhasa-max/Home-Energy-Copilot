;; Automation and Actions Contract
;; Device control, tariff switching, and reminder orchestration

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u200))
(define-constant err-action-not-found (err u201))
(define-constant err-invalid-schedule (err u202))
(define-constant err-device-not-found (err u203))
(define-constant err-tariff-not-found (err u204))
(define-constant err-reminder-not-found (err u205))

;; Maximum schedule items per device
(define-constant max-schedules u20)

;; Data Variables
(define-data-var system-operator principal contract-owner)
(define-data-var total-actions-executed uint u0)
(define-data-var total-reminders-sent uint u0)
(define-data-var total-tariff-switches uint u0)

;; Device Registry
(define-map devices
    { device-id: (string-ascii 64) }
    {
        owner: principal,
        device-type: (string-ascii 32),
        registered-at: uint,
        control-enabled: bool,
        current-state: (string-ascii 20), ;; "on", "off", "standby", "scheduled"
        last-action-time: uint
    }
)

;; Device Control Actions
(define-map device-actions
    { action-id: (string-ascii 64) }
    {
        device-id: (string-ascii 64),
        action-type: (string-ascii 20), ;; "turn-on", "turn-off", "schedule", "dim"
        initiated-by: principal,
        executed-at: uint,
        status: (string-ascii 10), ;; "pending", "executed", "failed"
        result: (optional (string-utf8 128))
    }
)

;; Device Schedules
(define-map device-schedules
    { device-id: (string-ascii 64), schedule-id: (string-ascii 32) }
    {
        action-type: (string-ascii 20),
        trigger-time: uint, ;; Block height or timestamp
        repeat-interval: uint, ;; 0 for one-time, otherwise repeat every N blocks
        enabled: bool,
        last-triggered: uint
    }
)

;; Tariff Plans
(define-map tariff-plans
    { tariff-id: (string-ascii 32) }
    {
        provider: (string-ascii 32),
        plan-name: (string-utf8 64),
        rate-type: (string-ascii 20), ;; "flat", "time-of-use", "tiered"
        base-rate: uint, ;; Micro-cents per kWh
        peak-rate: uint,
        off-peak-rate: uint
    }
)

;; User Tariff Subscriptions
(define-map user-tariffs
    { user: principal }
    {
        current-tariff: (string-ascii 32),
        switched-at: uint,
        auto-switch-enabled: bool,
        switch-threshold: uint ;; Savings threshold in micro-cents to trigger switch
    }
)

;; Tariff Switch History
(define-map tariff-switches
    { switch-id: (string-ascii 64) }
    {
        user: principal,
        from-tariff: (string-ascii 32),
        to-tariff: (string-ascii 32),
        switched-at: uint,
        estimated-savings: uint,
        reason: (string-utf8 128)
    }
)

;; Reminders
(define-map reminders
    { reminder-id: (string-ascii 64) }
    {
        user: principal,
        reminder-type: (string-ascii 20), ;; "maintenance", "bill", "usage", "savings"
        message: (string-utf8 256),
        created-at: uint,
        trigger-time: uint,
        sent: bool,
        sent-at: (optional uint)
    }
)

;; User Preferences
(define-map user-preferences
    { user: principal }
    {
        auto-control-enabled: bool,
        min-temp: uint, ;; For thermostats
        max-temp: uint,
        peak-avoidance: bool,
        notifications-enabled: bool
    }
)

;; Read-only functions

;; Get device details
(define-read-only (get-device (device-id (string-ascii 64)))
    (map-get? devices { device-id: device-id })
)

;; Get device action
(define-read-only (get-device-action (action-id (string-ascii 64)))
    (map-get? device-actions { action-id: action-id })
)

;; Get device schedule
(define-read-only (get-device-schedule (device-id (string-ascii 64)) (schedule-id (string-ascii 32)))
    (map-get? device-schedules { device-id: device-id, schedule-id: schedule-id })
)

;; Get tariff plan
(define-read-only (get-tariff-plan (tariff-id (string-ascii 32)))
    (map-get? tariff-plans { tariff-id: tariff-id })
)

;; Get user tariff
(define-read-only (get-user-tariff (user principal))
    (map-get? user-tariffs { user: user })
)

;; Get tariff switch
(define-read-only (get-tariff-switch (switch-id (string-ascii 64)))
    (map-get? tariff-switches { switch-id: switch-id })
)

;; Get reminder
(define-read-only (get-reminder (reminder-id (string-ascii 64)))
    (map-get? reminders { reminder-id: reminder-id })
)

;; Get user preferences
(define-read-only (get-user-preferences (user principal))
    (map-get? user-preferences { user: user })
)

;; Get total actions
(define-read-only (get-total-actions)
    (ok (var-get total-actions-executed))
)

;; Public functions

;; Register a device
(define-public (register-device
    (device-id (string-ascii 64))
    (device-type (string-ascii 32))
    (control-enabled bool)
)
    (let
        (
            (caller tx-sender)
        )
        ;; Validate device doesn't exist
        (asserts! (is-none (get-device device-id)) (err u204)) ;; Duplicate
        
        (map-set devices
            { device-id: device-id }
            {
                owner: caller,
                device-type: device-type,
                registered-at: stacks-block-height,
                control-enabled: control-enabled,
                current-state: "off",
                last-action-time: u0
            }
        )
        
        (ok device-id)
    )
)

;; Execute device action
(define-public (execute-device-action
    (action-id (string-ascii 64))
    (device-id (string-ascii 64))
    (action-type (string-ascii 20))
)
    (let
        (
            (device-data (unwrap! (get-device device-id) err-device-not-found))
            (caller tx-sender)
        )
        ;; Only owner or system operator can control
        (asserts! 
            (or 
                (is-eq caller (get owner device-data))
                (is-eq caller (var-get system-operator))
            )
            err-not-authorized
        )
        (asserts! (get control-enabled device-data) err-not-authorized)
        
        ;; Record action
        (map-set device-actions
            { action-id: action-id }
            {
                device-id: device-id,
                action-type: action-type,
                initiated-by: caller,
                executed-at: stacks-block-height,
                status: "executed",
                result: none
            }
        )
        
        ;; Update device state based on action
        (map-set devices
            { device-id: device-id }
            (merge device-data {
                current-state: action-type,
                last-action-time: stacks-block-height
            })
        )
        
        ;; Increment counter
        (var-set total-actions-executed (+ (var-get total-actions-executed) u1))
        
        (ok true)
    )
)

;; Create device schedule
(define-public (create-device-schedule
    (device-id (string-ascii 64))
    (schedule-id (string-ascii 32))
    (action-type (string-ascii 20))
    (trigger-time uint)
    (repeat-interval uint)
)
    (let
        (
            (device-data (unwrap! (get-device device-id) err-device-not-found))
        )
        ;; Only owner can schedule
        (asserts! (is-eq tx-sender (get owner device-data)) err-not-authorized)
        (asserts! (> trigger-time stacks-block-height) err-invalid-schedule)
        
        (map-set device-schedules
            { device-id: device-id, schedule-id: schedule-id }
            {
                action-type: action-type,
                trigger-time: trigger-time,
                repeat-interval: repeat-interval,
                enabled: true,
                last-triggered: u0
            }
        )
        
        (ok true)
    )
)

;; Register tariff plan
(define-public (register-tariff-plan
    (tariff-id (string-ascii 32))
    (provider (string-ascii 32))
    (plan-name (string-utf8 64))
    (rate-type (string-ascii 20))
    (base-rate uint)
    (peak-rate uint)
    (off-peak-rate uint)
)
    (begin
        ;; Only system operator can register tariffs
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        
        (map-set tariff-plans
            { tariff-id: tariff-id }
            {
                provider: provider,
                plan-name: plan-name,
                rate-type: rate-type,
                base-rate: base-rate,
                peak-rate: peak-rate,
                off-peak-rate: off-peak-rate
            }
        )
        
        (ok true)
    )
)

;; Switch user tariff
(define-public (switch-tariff
    (switch-id (string-ascii 64))
    (to-tariff (string-ascii 32))
    (estimated-savings uint)
    (reason (string-utf8 128))
)
    (let
        (
            (caller tx-sender)
            (current-tariff-data (default-to 
                { current-tariff: "", switched-at: u0, auto-switch-enabled: false, switch-threshold: u0 }
                (get-user-tariff caller)
            ))
        )
        ;; Validate new tariff exists
        (asserts! (is-some (get-tariff-plan to-tariff)) err-tariff-not-found)
        
        ;; Record switch
        (map-set tariff-switches
            { switch-id: switch-id }
            {
                user: caller,
                from-tariff: (get current-tariff current-tariff-data),
                to-tariff: to-tariff,
                switched-at: stacks-block-height,
                estimated-savings: estimated-savings,
                reason: reason
            }
        )
        
        ;; Update user tariff
        (map-set user-tariffs
            { user: caller }
            (merge current-tariff-data {
                current-tariff: to-tariff,
                switched-at: stacks-block-height
            })
        )
        
        ;; Increment counter
        (var-set total-tariff-switches (+ (var-get total-tariff-switches) u1))
        
        (ok true)
    )
)

;; Create reminder
(define-public (create-reminder
    (reminder-id (string-ascii 64))
    (reminder-type (string-ascii 20))
    (message (string-utf8 256))
    (trigger-time uint)
)
    (let
        (
            (caller tx-sender)
        )
        (asserts! (> trigger-time stacks-block-height) err-invalid-schedule)
        
        (map-set reminders
            { reminder-id: reminder-id }
            {
                user: caller,
                reminder-type: reminder-type,
                message: message,
                created-at: stacks-block-height,
                trigger-time: trigger-time,
                sent: false,
                sent-at: none
            }
        )
        
        (ok true)
    )
)

;; Mark reminder as sent
(define-public (mark-reminder-sent (reminder-id (string-ascii 64)))
    (let
        (
            (reminder-data (unwrap! (get-reminder reminder-id) err-reminder-not-found))
        )
        ;; Only system operator can mark as sent
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        
        (map-set reminders
            { reminder-id: reminder-id }
            (merge reminder-data {
                sent: true,
                sent-at: (some stacks-block-height)
            })
        )
        
        ;; Increment counter
        (var-set total-reminders-sent (+ (var-get total-reminders-sent) u1))
        
        (ok true)
    )
)

;; Update user preferences
(define-public (update-preferences
    (auto-control-enabled bool)
    (min-temp uint)
    (max-temp uint)
    (peak-avoidance bool)
    (notifications-enabled bool)
)
    (begin
        (map-set user-preferences
            { user: tx-sender }
            {
                auto-control-enabled: auto-control-enabled,
                min-temp: min-temp,
                max-temp: max-temp,
                peak-avoidance: peak-avoidance,
                notifications-enabled: notifications-enabled
            }
        )
        
        (ok true)
    )
)

;; Enable auto tariff switching
(define-public (enable-auto-tariff-switch (switch-threshold uint))
    (let
        (
            (caller tx-sender)
            (tariff-data (default-to 
                { current-tariff: "", switched-at: u0, auto-switch-enabled: false, switch-threshold: u0 }
                (get-user-tariff caller)
            ))
        )
        (map-set user-tariffs
            { user: caller }
            (merge tariff-data {
                auto-switch-enabled: true,
                switch-threshold: switch-threshold
            })
        )
        
        (ok true)
    )
)

;; Update system operator
(define-public (set-system-operator (new-operator principal))
    (begin
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        (var-set system-operator new-operator)
        (ok true)
    )
)

;; title: automation-and-actions
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

