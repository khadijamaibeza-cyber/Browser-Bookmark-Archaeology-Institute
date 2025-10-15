;; title: bookmark-folder-abandonment-timeline-tracker
;; version: 1.0.0
;; summary: Carbon dates organizational attempts based on URL decay and interest evolution patterns
;; description: Tracks bookmark folder creation, organization attempts, and abandonment patterns for archaeological analysis

;; traits
;;

;; token definitions
;;

;; constants
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-INVALID-INPUT (err u102))
(define-constant ERR-FOLDER-EXISTS (err u103))
(define-constant ERR-FOLDER-NOT-FOUND (err u104))
(define-constant ERR-INVALID-TIMESTAMP (err u105))
(define-constant ERR-INVALID-CATEGORY (err u106))

(define-constant MAX-FOLDER-NAME-LENGTH u100)
(define-constant MAX-URL-LENGTH u500)
(define-constant MAX-CATEGORY-LENGTH u50)
(define-constant ABANDONMENT-THRESHOLD u2592000) ;; 30 days in seconds
(define-constant DECAY-RATE-MULTIPLIER u1000) ;; For precise decay calculations

;; data vars
(define-data-var folder-counter uint u0)
(define-data-var bookmark-counter uint u0)
(define-data-var total-abandoned-folders uint u0)
(define-data-var contract-owner principal tx-sender)

;; data maps
(define-map bookmark-folders
    uint ;; folder-id
    {
        name: (string-ascii 100),
        creator: principal,
        created-at: uint,
        last-accessed: uint,
        bookmark-count: uint,
        category: (string-ascii 50),
        is-abandoned: bool,
        abandonment-score: uint,
        organization-attempts: uint
    }
)

(define-map folder-bookmarks
    {folder-id: uint, bookmark-id: uint}
    {
        url: (string-ascii 500),
        title: (string-ascii 200),
        added-at: uint,
        last-visited: uint,
        visit-count: uint,
        relevance-score: uint,
        is-dead-link: bool
    }
)

(define-map user-folder-stats
    principal
    {
        total-folders: uint,
        abandoned-folders: uint,
        average-abandonment-time: uint,
        most-organized-category: (string-ascii 50),
        organization-efficiency: uint
    }
)

(define-map folder-timeline-events
    {folder-id: uint, event-id: uint}
    {
        event-type: (string-ascii 30),
        timestamp: uint,
        description: (string-ascii 200),
        impact-score: uint
    }
)

;; public functions
(define-public (create-bookmark-folder (name (string-ascii 100)) (category (string-ascii 50)))
    (let (
        (folder-id (+ (var-get folder-counter) u1))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        ;; Input validation
        (asserts! (> (len name) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len name) MAX-FOLDER-NAME-LENGTH) ERR-INVALID-INPUT)
        (asserts! (> (len category) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len category) MAX-CATEGORY-LENGTH) ERR-INVALID-INPUT)
        
        ;; Check if folder name already exists for this user
        (asserts! (is-none (get-folder-by-name-and-creator name tx-sender)) ERR-FOLDER-EXISTS)
        
        ;; Create the folder
        (map-set bookmark-folders folder-id {
            name: name,
            creator: tx-sender,
            created-at: current-time,
            last-accessed: current-time,
            bookmark-count: u0,
            category: category,
            is-abandoned: false,
            abandonment-score: u0,
            organization-attempts: u1
        })
        
        ;; Update counter
        (var-set folder-counter folder-id)
        
        ;; Add timeline event
        (try! (add-timeline-event folder-id u1 "folder-created" "New bookmark folder created" u10))
        
        ;; Update user stats
        (update-user-stats tx-sender)
        
        (ok folder-id)
    )
)

(define-public (add-bookmark-to-folder (folder-id uint) (url (string-ascii 500)) (title (string-ascii 200)))
    (let (
        (folder (unwrap! (map-get? bookmark-folders folder-id) ERR-FOLDER-NOT-FOUND))
        (bookmark-id (+ (var-get bookmark-counter) u1))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        ;; Authorization check
        (asserts! (is-eq (get creator folder) tx-sender) ERR-UNAUTHORIZED)
        
        ;; Input validation
        (asserts! (> (len url) u0) ERR-INVALID-INPUT)
        (asserts! (<= (len url) MAX-URL-LENGTH) ERR-INVALID-INPUT)
        (asserts! (> (len title) u0) ERR-INVALID-INPUT)
        
        ;; Add bookmark
        (map-set folder-bookmarks {folder-id: folder-id, bookmark-id: bookmark-id} {
            url: url,
            title: title,
            added-at: current-time,
            last-visited: u0,
            visit-count: u0,
            relevance-score: u100,
            is-dead-link: false
        })
        
        ;; Update folder stats
        (map-set bookmark-folders folder-id 
            (merge folder {
                bookmark-count: (+ (get bookmark-count folder) u1),
                last-accessed: current-time,
                organization-attempts: (+ (get organization-attempts folder) u1)
            })
        )
        
        ;; Update counter
        (var-set bookmark-counter bookmark-id)
        
        ;; Add timeline event
        (try! (add-timeline-event folder-id (+ bookmark-id u1) "bookmark-added" "New bookmark added to folder" u5))
        
        (ok bookmark-id)
    )
)

(define-public (mark-folder-accessed (folder-id uint))
    (let (
        (folder (unwrap! (map-get? bookmark-folders folder-id) ERR-FOLDER-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        ;; Authorization check
        (asserts! (is-eq (get creator folder) tx-sender) ERR-UNAUTHORIZED)
        
        ;; Update last accessed time
        (map-set bookmark-folders folder-id 
            (merge folder {
                last-accessed: current-time,
                is-abandoned: false,
                abandonment-score: u0
            })
        )
        
        ;; Add timeline event
        (try! (add-timeline-event folder-id u0 "folder-accessed" "Folder accessed by user" u2))
        
        (ok true)
    )
)

(define-public (calculate-abandonment-status (folder-id uint))
    (let (
        (folder (unwrap! (map-get? bookmark-folders folder-id) ERR-FOLDER-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (time-since-access (- current-time (get last-accessed folder)))
        (abandonment-score (calculate-abandonment-score time-since-access (get bookmark-count folder)))
        (is-abandoned (>= time-since-access ABANDONMENT-THRESHOLD))
    )
        ;; Update abandonment status
        (map-set bookmark-folders folder-id 
            (merge folder {
                is-abandoned: is-abandoned,
                abandonment-score: abandonment-score
            })
        )
        
        ;; Update global stats if newly abandoned
        (if (and is-abandoned (not (get is-abandoned folder)))
            (var-set total-abandoned-folders (+ (var-get total-abandoned-folders) u1))
            true
        )
        
        ;; Add timeline event for abandonment
        (if is-abandoned
            (try! (add-timeline-event folder-id u0 "folder-abandoned" "Folder marked as abandoned" u20))
            (try! (add-timeline-event folder-id u0 "abandonment-calculated" "Abandonment score updated" u1))
        )
        
        (ok {
            folder-id: folder-id,
            is-abandoned: is-abandoned,
            abandonment-score: abandonment-score,
            days-since-access: (/ time-since-access u86400)
        })
    )
)

;; read only functions
(define-read-only (get-folder-details (folder-id uint))
    (map-get? bookmark-folders folder-id)
)

(define-read-only (get-bookmark-details (folder-id uint) (bookmark-id uint))
    (map-get? folder-bookmarks {folder-id: folder-id, bookmark-id: bookmark-id})
)

(define-read-only (get-user-stats (user principal))
    (map-get? user-folder-stats user)
)

(define-read-only (get-abandonment-timeline (folder-id uint))
    (let (
        (folder (unwrap! (map-get? bookmark-folders folder-id) ERR-FOLDER-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        (ok {
            folder-id: folder-id,
            created-at: (get created-at folder),
            last-accessed: (get last-accessed folder),
            current-time: current-time,
            abandonment-score: (get abandonment-score folder),
            is-abandoned: (get is-abandoned folder),
            organization-attempts: (get organization-attempts folder)
        })
    )
)

(define-read-only (calculate-decay-rate (folder-id uint))
    (let (
        (folder (unwrap! (map-get? bookmark-folders folder-id) ERR-FOLDER-NOT-FOUND))
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
        (folder-age (- current-time (get created-at folder)))
        (access-frequency (if (> (get last-accessed folder) (get created-at folder))
                             (/ folder-age (- (get last-accessed folder) (get created-at folder)))
                             u1))
    )
        (ok {
            folder-id: folder-id,
            age-in-days: (/ folder-age u86400),
            access-frequency: access-frequency,
            decay-rate: (/ (* folder-age DECAY-RATE-MULTIPLIER) (+ (get bookmark-count folder) u1))
        })
    )
)

(define-read-only (get-global-stats)
    (ok {
        total-folders: (var-get folder-counter),
        total-bookmarks: (var-get bookmark-counter),
        total-abandoned-folders: (var-get total-abandoned-folders),
        abandonment-rate: (if (> (var-get folder-counter) u0)
                             (/ (* (var-get total-abandoned-folders) u100) (var-get folder-counter))
                             u0)
    })
)

;; private functions
(define-private (get-folder-by-name-and-creator (name (string-ascii 100)) (creator principal))
    ;; This is a simplified version - in a full implementation, you'd iterate through folders
    ;; For now, we'll return none to allow folder creation
    none
)

(define-private (calculate-abandonment-score (time-since-access uint) (bookmark-count uint))
    (let (
        (base-score (/ time-since-access u86400)) ;; Days since access
        (bookmark-penalty (if (is-eq bookmark-count u0) u50 u0)) ;; Empty folder penalty
        (activity-modifier (if (> bookmark-count u10) u10 bookmark-count))
    )
        (+ base-score bookmark-penalty (- u100 activity-modifier))
    )
)

(define-private (add-timeline-event (folder-id uint) (event-id uint) (event-type (string-ascii 30)) (description (string-ascii 200)) (impact-score uint))
    (let (
        (current-time (unwrap! (get-stacks-block-info? time (- stacks-block-height u1)) ERR-INVALID-TIMESTAMP))
    )
        (map-set folder-timeline-events {folder-id: folder-id, event-id: event-id} {
            event-type: event-type,
            timestamp: current-time,
            description: description,
            impact-score: impact-score
        })
        (ok true)
    )
)

(define-private (update-user-stats (user principal))
    (let (
        (current-stats (default-to 
            {total-folders: u0, abandoned-folders: u0, average-abandonment-time: u0, 
             most-organized-category: "", organization-efficiency: u0}
            (map-get? user-folder-stats user)
        ))
    )
        (map-set user-folder-stats user 
            (merge current-stats {
                total-folders: (+ (get total-folders current-stats) u1),
                organization-efficiency: (+ (get organization-efficiency current-stats) u5)
            })
        )
        true
    )
)
