;; Energy Insights Contract
;; NILM models, baseline comparisons, and carbon intensity tracking

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-meter-not-found (err u101))
(define-constant err-invalid-reading (err u102))
(define-constant err-device-not-found (err u103))
(define-constant err-baseline-not-found (err u104))
(define-constant err-invalid-timeframe (err u105))

;; Data Variables
(define-data-var system-operator principal contract-owner)
(define-data-var total-meters-registered uint u0)
(define-data-var total-readings-processed uint u0)
(define-data-var baseline-update-interval uint u2880) ;; 2 days in blocks (~10min blocks)

;; Smart Meter Registry
(define-map meters
    { meter-id: (string-ascii 64) }
    {
        owner: principal,
        location-hash: (buff 32),
        registered-at: uint,
        tariff-plan: (string-ascii 20),
        status: (string-ascii 10), ;; "active", "paused", "inactive"
        total-consumption: uint, ;; Total kWh in micro-units (1 kWh = 1,000,000)
        last-reading-time: uint
    }
)

;; Energy Readings (hourly granularity)
(define-map readings
    { meter-id: (string-ascii 64), timestamp: uint }
    {
        consumption: uint, ;; kWh in micro-units
        carbon-intensity: uint, ;; gCO2/kWh
        recorded-at: uint
    }
)

;; Device Signatures (NILM profiles)
(define-map device-signatures
    { device-type: (string-ascii 32) }
    {
        avg-power: uint, ;; Watts
        power-variance: uint,
        duty-cycle: uint, ;; Percentage 0-100
        signature-hash: (buff 32)
    }
)

;; Detected Devices per Meter
(define-map meter-devices
    { meter-id: (string-ascii 64), device-id: (string-ascii 32) }
    {
        device-type: (string-ascii 32),
        estimated-consumption: uint, ;; kWh in micro-units
        confidence: uint, ;; 0-100 percentage
        last-detected: uint
    }
)

;; Baseline Consumption Data
(define-map baselines
    { meter-id: (string-ascii 64), baseline-type: (string-ascii 20) }
    {
        avg-daily-kwh: uint,
        avg-monthly-kwh: uint,
        calculated-at: uint,
        sample-size: uint
    }
)

;; Carbon Intensity Records (grid-level)
(define-map carbon-intensity-grid
    { region: (string-ascii 10), hour-block: uint }
    { intensity: uint } ;; gCO2/kWh
)

;; Efficiency Scores
(define-map efficiency-scores
    { meter-id: (string-ascii 64) }
    {
        score: uint, ;; 0-100
        calculated-at: uint,
        peer-percentile: uint, ;; 0-100
        recommendations: (string-utf8 256)
    }
)

;; Read-only functions

;; Get meter details
(define-read-only (get-meter (meter-id (string-ascii 64)))
    (map-get? meters { meter-id: meter-id })
)

;; Get reading for specific timestamp
(define-read-only (get-reading (meter-id (string-ascii 64)) (timestamp uint))
    (map-get? readings { meter-id: meter-id, timestamp: timestamp })
)

;; Get device signature
(define-read-only (get-device-signature (device-type (string-ascii 32)))
    (map-get? device-signatures { device-type: device-type })
)

;; Get detected device
(define-read-only (get-meter-device (meter-id (string-ascii 64)) (device-id (string-ascii 32)))
    (map-get? meter-devices { meter-id: meter-id, device-id: device-id })
)

;; Get baseline
(define-read-only (get-baseline (meter-id (string-ascii 64)) (baseline-type (string-ascii 20)))
    (map-get? baselines { meter-id: meter-id, baseline-type: baseline-type })
)

;; Get carbon intensity for region/time
(define-read-only (get-carbon-intensity (region (string-ascii 10)) (hour-block uint))
    (map-get? carbon-intensity-grid { region: region, hour-block: hour-block })
)

;; Get efficiency score
(define-read-only (get-efficiency-score (meter-id (string-ascii 64)))
    (map-get? efficiency-scores { meter-id: meter-id })
)

;; Check if meter exists
(define-read-only (meter-exists (meter-id (string-ascii 64)))
    (is-some (map-get? meters { meter-id: meter-id }))
)

;; Get total meters
(define-read-only (get-total-meters)
    (ok (var-get total-meters-registered))
)

;; Get total readings
(define-read-only (get-total-readings)
    (ok (var-get total-readings-processed))
)

;; Public functions

;; Register a smart meter
(define-public (register-meter
    (meter-id (string-ascii 64))
    (location-hash (buff 32))
    (tariff-plan (string-ascii 20))
)
    (let
        (
            (caller tx-sender)
        )
        ;; Validations
        (asserts! (not (meter-exists meter-id)) (err u104)) ;; Duplicate meter
        
        ;; Register meter
        (map-set meters
            { meter-id: meter-id }
            {
                owner: caller,
                location-hash: location-hash,
                registered-at: stacks-block-height,
                tariff-plan: tariff-plan,
                status: "active",
                total-consumption: u0,
                last-reading-time: u0
            }
        )
        
        ;; Increment counter
        (var-set total-meters-registered (+ (var-get total-meters-registered) u1))
        
        (ok meter-id)
    )
)

;; Submit energy reading
(define-public (submit-reading
    (meter-id (string-ascii 64))
    (timestamp uint)
    (consumption uint)
    (carbon-intensity uint)
)
    (let
        (
            (meter-data (unwrap! (get-meter meter-id) err-meter-not-found))
        )
        ;; Only owner can submit
        (asserts! (is-eq tx-sender (get owner meter-data)) err-not-authorized)
        (asserts! (is-eq (get status meter-data) "active") err-not-authorized)
        (asserts! (> consumption u0) err-invalid-reading)
        
        ;; Store reading
        (map-set readings
            { meter-id: meter-id, timestamp: timestamp }
            {
                consumption: consumption,
                carbon-intensity: carbon-intensity,
                recorded-at: stacks-block-height
            }
        )
        
        ;; Update meter totals
        (map-set meters
            { meter-id: meter-id }
            (merge meter-data {
                total-consumption: (+ (get total-consumption meter-data) consumption),
                last-reading-time: timestamp
            })
        )
        
        ;; Increment counter
        (var-set total-readings-processed (+ (var-get total-readings-processed) u1))
        
        (ok true)
    )
)

;; Register device signature (NILM model)
(define-public (register-device-signature
    (device-type (string-ascii 32))
    (avg-power uint)
    (power-variance uint)
    (duty-cycle uint)
    (signature-hash (buff 32))
)
    (begin
        ;; Only system operator
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        (asserts! (<= duty-cycle u100) err-invalid-reading)
        
        (map-set device-signatures
            { device-type: device-type }
            {
                avg-power: avg-power,
                power-variance: power-variance,
                duty-cycle: duty-cycle,
                signature-hash: signature-hash
            }
        )
        
        (ok true)
    )
)

;; Record detected device (NILM disaggregation result)
(define-public (record-detected-device
    (meter-id (string-ascii 64))
    (device-id (string-ascii 32))
    (device-type (string-ascii 32))
    (estimated-consumption uint)
    (confidence uint)
)
    (let
        (
            (meter-data (unwrap! (get-meter meter-id) err-meter-not-found))
        )
        ;; Only system operator or meter owner
        (asserts! 
            (or 
                (is-eq tx-sender (var-get system-operator))
                (is-eq tx-sender (get owner meter-data))
            )
            err-not-authorized
        )
        (asserts! (<= confidence u100) err-invalid-reading)
        
        (map-set meter-devices
            { meter-id: meter-id, device-id: device-id }
            {
                device-type: device-type,
                estimated-consumption: estimated-consumption,
                confidence: confidence,
                last-detected: stacks-block-height
            }
        )
        
        (ok true)
    )
)

;; Calculate and store baseline
(define-public (calculate-baseline
    (meter-id (string-ascii 64))
    (baseline-type (string-ascii 20))
    (avg-daily-kwh uint)
    (avg-monthly-kwh uint)
    (sample-size uint)
)
    (let
        (
            (meter-data (unwrap! (get-meter meter-id) err-meter-not-found))
        )
        ;; Only system operator or meter owner
        (asserts! 
            (or 
                (is-eq tx-sender (var-get system-operator))
                (is-eq tx-sender (get owner meter-data))
            )
            err-not-authorized
        )
        
        (map-set baselines
            { meter-id: meter-id, baseline-type: baseline-type }
            {
                avg-daily-kwh: avg-daily-kwh,
                avg-monthly-kwh: avg-monthly-kwh,
                calculated-at: stacks-block-height,
                sample-size: sample-size
            }
        )
        
        (ok true)
    )
)

;; Update carbon intensity for grid region
(define-public (update-carbon-intensity
    (region (string-ascii 10))
    (hour-block uint)
    (intensity uint)
)
    (begin
        ;; Only system operator
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        
        (map-set carbon-intensity-grid
            { region: region, hour-block: hour-block }
            { intensity: intensity }
        )
        
        (ok true)
    )
)

;; Calculate and store efficiency score
(define-public (update-efficiency-score
    (meter-id (string-ascii 64))
    (score uint)
    (peer-percentile uint)
    (recommendations (string-utf8 256))
)
    (let
        (
            (meter-data (unwrap! (get-meter meter-id) err-meter-not-found))
        )
        ;; Only system operator
        (asserts! (is-eq tx-sender (var-get system-operator)) err-not-authorized)
        (asserts! (<= score u100) err-invalid-reading)
        (asserts! (<= peer-percentile u100) err-invalid-reading)
        
        (map-set efficiency-scores
            { meter-id: meter-id }
            {
                score: score,
                calculated-at: stacks-block-height,
                peer-percentile: peer-percentile,
                recommendations: recommendations
            }
        )
        
        (ok true)
    )
)

;; Update meter status
(define-public (update-meter-status
    (meter-id (string-ascii 64))
    (new-status (string-ascii 10))
)
    (let
        (
            (meter-data (unwrap! (get-meter meter-id) err-meter-not-found))
        )
        ;; Only owner
        (asserts! (is-eq tx-sender (get owner meter-data)) err-not-authorized)
        
        (map-set meters
            { meter-id: meter-id }
            (merge meter-data { status: new-status })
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

;; title: energy-insights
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

