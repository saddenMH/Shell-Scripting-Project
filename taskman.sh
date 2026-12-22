#!/bin/bash

# Section A - paths, constants, utilities

# taskman.sh may override DATA_DIR (option -f) BEFORE calling init_data_dir.
if [[ -z $DATA_DIR ]]; then
    DATA_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/data"
fi
if [[ -z $REF_DATE ]]; then
    REF_DATE=$(date +%F)
fi
err() {
    printf 'Error: %s\n' "$*" >&2
}

# Remove leading and trailing white space from $1.
trim() {
    printf '%s\n' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

# Set the path variables from DATA_DIR (called again if DATA_DIR changes).
set_data_paths() {
    PROJECTS_FILE="$DATA_DIR/projects.txt"
    TASKS_FILE="$DATA_DIR/tasks.txt"
    COUNTERS_FILE="$DATA_DIR/counters.txt"
    ACTIVITY_LOG="$DATA_DIR/activity.log"
    NOTIF_LOG="$DATA_DIR/notifications.log"
}
set_data_paths

# Section B - data directory, IDs, safe writing, logging

init_data_dir() {
    set_data_paths
    mkdir -p "$DATA_DIR" || { err "cannot create data directory '$DATA_DIR'"; return 1; }
    for f in "$PROJECTS_FILE" "$TASKS_FILE" "$ACTIVITY_LOG" "$NOTIF_LOG"; do
        if [[ ! -e $f ]]; then
            : > "$f" || { err "cannot create '$f'"; return 1; }
        fi
    done
    if [[ ! -e $COUNTERS_FILE ]]; then
        printf 'LAST_PROJECT=0\nLAST_TASK=0\n' > "$COUNTERS_FILE" ||
            { err "cannot create '$COUNTERS_FILE'"; return 1; }
    fi
    return 0
}

# Runs COMMAND with its output sent to a temporary file in the DATA directory
# (same filesystem as TARGET), and only if COMMAND succeeds moves the temp file
# over TARGET  . A failure leaves TARGET untouched 
safe_write() {
    target="$1"
    shift
    tmp=$(mktemp "$DATA_DIR/.tmp.XXXXXX") || { err "cannot create a temporary file in '$DATA_DIR'"; return 1; }
    if "$@" > "$tmp" && chmod 644 "$tmp" && mv -f "$tmp" "$target"; then
        return 0
    fi
    rm -f "$tmp"
    err "could not update '$target' (file left unchanged)"
    return 1
}

append_line() {
    awk '1' "$1"
    printf '%s\n' "$2"
}
next_id() {
    kind="$1"

    case "$kind" in
        project) key=LAST_PROJECT; prefix=P; file="$PROJECTS_FILE" ;;
        task)    key=LAST_TASK;    prefix=T; file="$TASKS_FILE" ;;
        *) err "Unknown ID type"; return 1 ;;
    esac

    last_used=$(awk -F= -v k="$key" '$1 == k {print $2}' "$COUNTERS_FILE")

    max_in_file=$(awk -F'|' -v p="$prefix" '
        substr($1,1,1) == p {
            n = substr($1,2)
            if (n > max) max = n
        }
        END {print max+0}
    ' "$file")
    if (( max_in_file > last_used )); then
        last_used=$max_in_file
    fi

    next=$((last_used + 1))

    safe_write "$COUNTERS_FILE" awk -F= -v OFS== -v k="$key" -v n="$next" '
        $1 == k {$2=n; found=1}
        {print}
        END {if (!found) print k "=" n}
    ' "$COUNTERS_FILE" || return 1

    printf '%s%03d\n' "$prefix" "$next"
}

# The date part is the reference date, the time part is the real clock time.
log_activity() {
    action="$1"
    id="$2"
    details="$3"
    entry=$(printf '[%s %s] %s %s - %s' "$REF_DATE" "$(date +%T)" "$action" "$id" "$details")
    safe_write "$ACTIVITY_LOG" append_line "$ACTIVITY_LOG" "$entry"
}
# confirm_yn "question"  -> exit 0 only if the user types y or yes (default No).
confirm_yn() {
    printf '%s [y/N]: ' "$1" >&2
    IFS= read -r ans || return 1
    ans=$(trim "$ans")
    ans=$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')
    [[ $ans == y || $ans == yes ]]
}

ask_until_valid() {
    ask_prompt="$1"
    ask_validator="$2"

    while true; do
        printf '%s' "$ask_prompt" >&2
        IFS= read -r ask_input || return 1
        ask_input=$(trim "$ask_input")

        if ask_value=$("$ask_validator" "$ask_input"); then
            printf '%s\n' "$ask_value"
            return 0
        fi
    done
}
# Section C - validators

validate_date() {
    d=$1
    if [[ ! $d =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        err "date must have the form YYYY-MM-DD"
        return 1
    fi
    if [[ $(date -d "$d" +%F 2>/dev/null) != "$d" ]]; then
        err "'$d' is not a real calendar date"
        return 1
    fi
    printf '%s\n' "$d"
}

validate_due_date() {
    d=$(validate_date "$1") || return 1
    if [[ $d < $REF_DATE ]]; then
        err "the due date must not be earlier than today ($REF_DATE)"
        return 1
    fi
    printf '%s\n' "$d"
}

validate_priority() {
    priority=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$priority" in
        high) echo High ;;
        medium) echo Medium ;;
        low) echo Low ;;
        *) err "priority must be High, Medium or Low"; return 1 ;;
    esac
}


validate_status() {
    status=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$status" in
        pending)     echo Pending ;;
        in-progress) echo In-Progress ;;
        completed)   echo Completed ;;
        *)
            err "status must be Pending, In-Progress or Completed"
            return 1 ;;
    esac
}


validate_initial_status() {
    if [[ -z $1 ]]; then echo Pending; return 0; fi
    s=$(validate_status "$1") || return 1
    if [[ $s == Completed ]]; then
        err "a new task cannot start as Completed; use Pending or In-Progress"
        return 1
    fi
    printf '%s\n' "$s"
}

validate_recurrence() {
    recurrence=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$recurrence" in
        none)    echo none ;;
        daily)   echo daily ;;
        weekly)  echo weekly ;;
        monthly) echo monthly ;;
        *)
            err "recurrence must be none, daily, weekly or monthly"
            return 1 ;;
    esac
}

_validate_text() {
    v=$1; label=$2
    if [[ -z $v ]]; then err "$label must not be empty"; return 1; fi
    if [[ $v == *"|"* ]]; then err "$label must not contain the pipe character |"; return 1; fi
    printf '%s\n' "$v"
}
validate_title()        { _validate_text "$1" "the title"; }
validate_project_name() { _validate_text "$1" "the project name"; }

_validate_word() {
    if [[ ! $1 =~ ^[A-Za-z]+$ ]]; then
        err "$2 must be one word, letters only"
        return 1
    fi
    printf '%s\n' "$1"
}
validate_category() { _validate_word "$1" "the category"; }
validate_owner()    { _validate_word "$1" "the owner"; }

validate_positive_int() {
   case "$1" in
        ""|*[!0-9]*|0*)
            err "please enter a positive whole number"
            return 1 ;;
    esac
    echo "$1"
}

validate_task_id() {
    id=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')

    if [[ $id != T* ]]; then
        err "a task ID looks like T012"
        return 1
    fi

    if ! task_exists "$id"; then
        err "task $id does not exist"
        return 1
    fi

    echo "$id"
}

validate_project_id() {
    id=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')

    if [[ $id != P* ]]; then
        err "a project ID looks like P002"
        return 1
    fi

    if ! project_exists "$id"; then
        err "project $id does not exist"
        return 1
    fi

    echo "$id"
}

validate_active_project() {
    id=$(validate_project_id "$1") || return 1
    if ! project_is_active "$id"; then
        err "project $id is Archived and accepts no new tasks"
        return 1
    fi
    printf '%s\n' "$id"
}

validate_dependencies() {
    raw=$(printf '%s' "$1" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
    out=""
    seen=","
    if [[ -z $raw || $raw == "-" || $raw == "NONE" ]]; then echo "-"; return 0; fi
    IFS=',' read -ra ids <<< "$raw"
    for id in "${ids[@]}"; do
        [[ -z $id ]] && continue
        if [[ ! $id =~ ^T[0-9]+$ ]]; then err "'$id' is not a task ID (use e.g. T012,T013)"; return 1; fi
        if ! task_exists "$id"; then err "dependency $id does not exist"; return 1; fi
        [[ $seen == *",$id,"* ]] && continue
        seen+="$id,"
        if [[ -z $out ]]; then
            out="$id"
        else
            out="$out,$id"
        fi
    done
    if [[ -z $out ]]; then
        echo "-"
    else
        echo "$out"
    fi
}
# Section D - helpers

task_exists()       { awk -F'|' -v id="$1" '$1 == id { f = 1 } END { exit !f }' "$TASKS_FILE"; }
project_exists()    { awk -F'|' -v id="$1" '$1 == id { f = 1 } END { exit !f }' "$PROJECTS_FILE"; }
project_is_active() { awk -F'|' -v id="$1" '$1 == id && $5 == "Active" { f = 1 } END { exit !f }' "$PROJECTS_FILE"; }
read_task_line()    { awk -F'|' -v id="$1" '$1 == id { print; exit }' "$TASKS_FILE"; }
read_project_line() { awk -F'|' -v id="$1" '$1 == id { print; exit }' "$PROJECTS_FILE"; }

# Helper for safe_write: print tasks.txt with column $2 of task $1 set to $3.
tasks_with_field() {
    NEWVAL="$3" awk -F'|' -v OFS='|' -v id="$1" -v col="$2" \
        '$1 == id { $col = ENVIRON["NEWVAL"] } { print }' "$TASKS_FILE"
}

# Helper for safe_write: print tasks.txt with task $1 completed on date $2,
# followed by the extra line $3 if it is not empty (the recurring copy).
tasks_with_completion() {
    awk -F'|' -v OFS='|' -v id="$1" -v ref="$2" \
        '$1 == id { $5 = "Completed"; $11 = ref } { print }' "$TASKS_FILE"
    if [[ -n $3 ]]; then printf '%s\n' "$3"; fi
}
# Section E - services
# ===== Service 1: Manage Projects 

list_projects() {
    if [[ ! -s $PROJECTS_FILE ]]; then echo "No projects yet."; return 0; fi
    printf '%-6s %-28s %-10s %-12s %-9s %s\n' ID NAME OWNER CREATED STATUS TASKS
    awk -F'|' 'FILENAME == ARGV[1] { n[$2]++; next }
               { printf "%-6s %-28s %-10s %-12s %-9s %d\n", $1, $2, $3, $4, $5, n[$1] + 0 }' \
        "$TASKS_FILE" "$PROJECTS_FILE"
}

add_project() {
    pname=$(ask_until_valid "Project name: " validate_project_name) || return 1
    owner=$(ask_until_valid "Owner (one word): " validate_owner) || return 1
    pid=$(next_id project) || return 1
    safe_write "$PROJECTS_FILE" append_line "$PROJECTS_FILE" \
        "$pid|$pname|$owner|$REF_DATE|Active" || return 1
    log_activity ADD_PROJECT "$pid" "\"$pname\" owned by $owner" || return 1
    echo "Project created with ID $pid."
}

archive_project() {
    pid=$(ask_until_valid "Project ID to archive: " validate_project_id) || return 1
    line=$(read_project_line "$pid")
    IFS='|' read -r _ pname _ _ pstatus <<< "$line"
    if [[ $pstatus == Archived ]]; then err "project $pid is already Archived"; return 1; fi
    open_tasks=$(awk -F'|' -v p="$pid" '$2 == p && $5 != "Completed" { print "  " $1 " " $3 " (" $5 ")" }' "$TASKS_FILE")
    if [[ -n $open_tasks ]]; then
        err "project $pid cannot be archived: these tasks are not completed:"
        printf '%s\n' "$open_tasks" >&2
        return 1
    fi
    confirm_yn "Archive project $pid \"$pname\"?" || { echo "Cancelled."; return 0; }
    safe_write "$PROJECTS_FILE" awk -F'|' -v OFS='|' -v id="$pid" \
        '$1 == id { $5 = "Archived" } { print }' "$PROJECTS_FILE" || return 1
    log_activity ARCHIVE_PROJECT "$pid" "\"$pname\" archived" || return 1
    echo "Project $pid archived."
}

manage_projects() {
    while true; do
        printf '\n--- Manage Projects ---\n'
        printf '1) Add project\n2) List projects\n3) Archive project\n0) Back\n'
        printf 'Choice: '
        IFS= read -r choice || return 1
        case "$(trim "$choice")" in
            1) add_project ;;
            2) list_projects ;;
            3) archive_project ;;
            0) return 0 ;;
            *) err "invalid choice" ;;
        esac
    done
}

# Service 2: Add Task
add_task() {
    project=$(ask_until_valid "Project ID (must be Active): " validate_active_project) || return 1
    title=$(ask_until_valid "Title: " validate_title) || return 1
    priority=$(ask_until_valid "Priority (High/Medium/Low): " validate_priority) || return 1
    due=$(ask_until_valid "Due date (YYYY-MM-DD): " validate_due_date) || return 1
    category=$(ask_until_valid "Category (one word): " validate_category) || return 1
    deps=$(ask_until_valid "Depends on (e.g. T001,T002 or - for none): " validate_dependencies) || return 1
    recurrence=$(ask_until_valid "Recurrence (none/daily/weekly/monthly): " validate_recurrence) || return 1
    status=$(ask_until_valid "Initial status (Pending/In-Progress, Enter = Pending): " validate_initial_status) || return 1
    tid=$(next_id task) || return 1
    safe_write "$TASKS_FILE" append_line "$TASKS_FILE" \
        "$tid|$project|$title|$priority|$status|$due|$category|$deps|$recurrence|$REF_DATE|-" || return 1
    log_activity ADD_TASK "$tid" "\"$title\" added to $project" || return 1
    echo "Task added with ID $tid."
}

# ===== Service 3: Update Task
# Dependencies cannot be changed, The log shows old and new value.
update_task() {
    tid=$(ask_until_valid "Task ID to update: " validate_task_id) || return 1
    line=$(read_task_line "$tid")
    IFS='|' read -r t_id t_proj t_title t_prio t_status t_due t_cat t_deps t_recur t_created t_done <<< "$line"
    if [[ $t_status == Completed ]]; then
        err "task $tid is Completed and cannot be updated"
        return 1
    fi
    printf 'Task %s: "%s" | %s | due %s | %s\n' "$tid" "$t_title" "$t_prio" "$t_due" "$t_cat"
    printf '1) Title\n2) Priority\n3) Due date\n4) Category\n0) Cancel\nField to change: '
    IFS= read -r choice || return 1
    case "$(trim "$choice")" in
        1) col=3; label=title;    old=$t_title; validator=validate_title ;;
        2) col=4; label=priority; old=$t_prio;  validator=validate_priority ;;
        3) col=6; label="due date"; old=$t_due; validator=validate_date ;;
        4) col=7; label=category; old=$t_cat;   validator=validate_category ;;
        0) echo "Cancelled."; return 0 ;;
        *) err "invalid choice"; return 1 ;;
    esac
    new_value=$(ask_until_valid "New $label (now: $old): " "$validator") || return 1
    if [[ $new_value == "$old" ]]; then echo "Nothing changed."; return 0; fi
    safe_write "$TASKS_FILE" tasks_with_field "$tid" "$col" "$new_value" || return 1
    log_activity UPDATE "$tid" "$label: \"$old\" -> \"$new_value\"" || return 1
    echo "Task $tid updated."
}
# ===== Service 4: Change Task Status
change_status() {
    tid=$(ask_until_valid "Task ID: " validate_task_id) || return 1
    line=$(read_task_line "$tid")
    IFS='|' read -r t_id t_proj t_title t_prio t_status t_due t_cat t_deps t_recur t_created t_done <<< "$line"
    if [[ $t_status == Completed ]]; then
        err "task $tid is Completed and cannot be changed or reopened"
        return 1
    fi
    new_status=$(ask_until_valid "New status (Pending/In-Progress/Completed) [now: $t_status]: " validate_status) || return 1

    #only the next step forward is allowed.
    case "$t_status" in
        Pending)     next_allowed=In-Progress ;;
        In-Progress) next_allowed=Completed ;;
    esac
    if [[ $new_status == "$t_status" ]]; then
        err "task $tid is already $t_status"
        return 1
    fi
    if [[ $new_status != "$next_allowed" ]]; then
        if [[ $t_status == Pending && $new_status == Completed ]]; then
            err "task $tid must be In-Progress before it can be Completed"
        else
            err "status only moves forward: Pending -> In-Progress -> Completed"
        fi
        return 1
    fi

    # Not completing: simple status change.
    if [[ $new_status != Completed ]]; then
        safe_write "$TASKS_FILE" tasks_with_field "$tid" 5 "$new_status" || return 1
        log_activity STATUS "$tid" "$t_status -> $new_status" || return 1
        echo "Task $tid is now $new_status."
        return 0
    fi

    # every dependency must be completed.
    blockers=$(list_blockers "$tid")
    if [[ -n $blockers ]]; then
        err "task $tid cannot be completed; unfinished dependencies:"
        while IFS='|' read -r bid bstatus; do
            printf '  %s (%s)\n' "$bid" "$bstatus" >&2
        done <<< "$blockers"
        return 1
    fi

    if [[ $t_recur == none || -z $t_recur ]]; then
        safe_write "$TASKS_FILE" tasks_with_completion "$tid" "$REF_DATE" "" || return 1
        log_activity STATUS "$tid" "$t_status -> Completed" || return 1
        echo "Task $tid completed."
        return 0
    fi

    # Recurring :complete it AND create the next occurrence in
    # ONE safe write, so either both changes happen or neither does.
    new_due=$(add_period "$t_due" "$t_recur")
    if ! validate_date "$new_due" > /dev/null 2>&1; then
        err "could not compute the next due date for $tid"
        return 1
    fi
    new_tid=$(next_id task) || return 1
    new_line="$new_tid|$t_proj|$t_title|$t_prio|Pending|$new_due|$t_cat|-|$t_recur|$REF_DATE|-"
    safe_write "$TASKS_FILE" tasks_with_completion "$tid" "$REF_DATE" "$new_line" || return 1
    log_activity STATUS "$tid" "$t_status -> Completed" || return 1
    log_activity RECUR "$new_tid" "created from $tid, due $new_due" || return 1
    echo "Task $tid completed. Next occurrence $new_tid created, due $new_due."
}

# ===== Service 5: Delete Task

delete_task() {
    tid=$(ask_until_valid "Task ID to delete: " validate_task_id) || return 1
    line=$(read_task_line "$tid")
    IFS='|' read -r _ _ title _ <<< "$line"
    dependents=$(list_dependents "$tid")
    if [[ -n $dependents ]]; then
        err "task $tid cannot be deleted; these tasks depend on it:"
        printf '  %s\n' $dependents >&2
        return 1
    fi
    confirm_yn "Delete task $tid \"$title\"?" || { echo "Cancelled."; return 0; }
    safe_write "$TASKS_FILE" awk -F'|' -v id="$tid" '$1 != id' "$TASKS_FILE" || return 1
    log_activity DELETE "$tid" "\"$title\"" || return 1
    echo "Task $tid deleted."
}

#service 12: Export Completed Tasks 

# Print the completed tasks (optionally of project $1) sorted by completion date.
completed_rows() {
    awk -F'|' -v p="$1" '$5 == "Completed" && (p == "" || $2 == p)' "$TASKS_FILE" |
        sort -t'|' -k11
}
# Helper for safe_write: the whole report text (header line + one line per task).
build_completed_report() {
    pid="$1"
    count=$(completed_rows "$pid" | wc -l)
    if [[ -n $pid ]]; then
        report_scope=" - project $pid"
    else
        report_scope=""
    fi
    printf 'Completed tasks report - reference date %s - %d task(s)%s\n' \
        "$REF_DATE" "$count" "$report_scope" 
    completed_rows "$pid" | awk -F'|' \
        '{ printf "%-6s %-6s %-40s %-8s %-9s due %s  completed %s\n", $1, $2, $3, $4, $7, $6, $11 }'
}

# Write completed_YYYY-MM-DD.txt in the data directory; tasks.txt is not changed.
export_completed() {
    pid=""
    while true; do
        printf 'Project ID (Enter = all projects): ' >&2
        IFS= read -r input || return 1
        input=$(trim "$input")
        [[ -z $input ]] && break
        if pid=$(validate_project_id "$input"); then break; fi
    done
    out_file="$DATA_DIR/completed_${REF_DATE}.txt"
    if [[ -e $out_file ]]; then
        confirm_yn "$(basename "$out_file") already exists. Overwrite?" || { echo "Cancelled."; return 0; }
    fi
    count=$(completed_rows "$pid" | wc -l)
    safe_write "$out_file" build_completed_report "$pid" || return 1
    echo "Exported $count completed task(s) to $out_file"
}

# Service 13: Activity History 

# Entries about a task: its own entries plus RECUR entries that name it as source.
task_history() {
    awk -v id="$1" '$4 == id || index($0, "created from " id ",") { print }' "$ACTIVITY_LOG"
}

# Entries about a project: the project's own entries, plus those of its tasks
# (tasks now in tasks.txt, tasks logged as "added to <project>", and their
# recurring copies) 
project_history() {
    pid="$1"
    ids=$(awk -F'|' -v p="$pid" '$2 == p { print $1 }' "$TASKS_FILE" | tr '\n' ' ')
    IDS="$ids" awk -v pid="$pid" '
        BEGIN { n = split(ENVIRON["IDS"], arr, " "); for (i = 1; i <= n; i++) set[arr[i]] = 1 }
        FNR == NR {                         # pass 1: collect the project'"'"'s task IDs
            if ($3 == "ADD_TASK" && $0 ~ (" added to " pid "$")) set[$4] = 1
            if ($3 == "RECUR" && match($0, /created from T[0-9]+/)) {
                src = substr($0, RSTART + 13, RLENGTH - 13)
                if (src in set) set[$4] = 1
            }
            next
        }
        ($4 == pid) || ($4 in set) { print } # pass 2: print matching entries
    ' "$ACTIVITY_LOG" "$ACTIVITY_LOG"
}

# Validator for a project or task ID that need not exist any more (history).
validate_any_id() {
    id=$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')
    if [[ ! $id =~ ^[PT][0-9]+$ ]]; then err "an ID looks like P002 or T012"; return 1; fi
    printf '%s\n' "$id"
}

# Show the last N entries, or all entries of one project/task ID.
activity_history() {
    result=""
    printf '\n--- Activity History ---\n1) Last N entries\n2) Entries of a project or task ID\n0) Back\nChoice: '
    IFS= read -r choice || return 1
    case "$(trim "$choice")" in
        1)
            n=$(ask_until_valid "How many entries? " validate_positive_int) || return 1
            result=$(tail -n "$n" "$ACTIVITY_LOG")
            ;;
        2)
            id=$(ask_until_valid "Project or task ID: " validate_any_id) || return 1
            if [[ $id == P* ]]; then result=$(project_history "$id"); else result=$(task_history "$id"); fi
            ;;
        0) return 0 ;;
        *) err "invalid choice"; return 1 ;;
    esac
    if [[ -z $result ]]; then echo "No matching entries."; else printf '%s\n' "$result"; fi
}


# Phase 1: Helper functions
# Resolve and validate the reference date
resolve_ref_date() {
    if [ "$#" -gt 0 ]
    then
        REF_DATE="$1"
    elif [ -v TODAY ]
    then
        REF_DATE="$TODAY"
    else
        REF_DATE=$(date +%F)
    fi

    if ! validate_date "$REF_DATE" > /dev/null
    then
        exit 2
    fi
}

# Calculate the next recurring due date
add_period() {
    local due_date="$1"
    local period="$2"

    case "$period" in
        daily)
            date -d "$due_date +1 day" +%F
            ;;
        weekly)
            date -d "$due_date +7 days" +%F
            ;;
        monthly)
            local day=$(date -d "$due_date" +%d)
            local next_month=$(date -d "${due_date:0:7}-01 +1 month" +%F)
            local last_day=$(date -d "$next_month +1 month -1 day" +%d)

            # Clamp the day if the next month is shorter
            if [ "$day" -gt "$last_day" ]
            then
                day="$last_day"
            fi

            echo "${next_month:0:7}-$day"
            ;;
        *)
            return 1
            ;;
    esac
}

# Calculate the signed difference between two dates
days_between() {
    local start_date="$1"
    local end_date="$2"
    local start_seconds=$(date -u -d "$start_date" +%s)
    local end_seconds=$(date -u -d "$end_date" +%s)

    echo $(( (end_seconds - start_seconds) / 86400 ))
}

# Retrieve a specific task field
get_task_field() {
    local task_id="$1"
    local field="$2"

    read_task_line "$task_id" | cut -d'|' -f "$field"
}

# Convert priorities into numerical sorting ranks
priority_rank() {
    case "$1" in
        High)
            echo 1
            ;;
        Medium)
            echo 2
            ;;
        Low)
            echo 3
            ;;
        *)
            return 1
            ;;
    esac
}

# Check whether a task is overdue
is_overdue() {
    local task_id="$1"
    local status=$(get_task_field "$task_id" 5)
    local due=$(get_task_field "$task_id" 6)

    if [ "$status" != "Completed" ] && [ -n "$due" ]
    then
        if [ "$(days_between "$due" "$REF_DATE")" -gt 0 ]
        then
            return 0
        fi
    fi

    return 1
}

# Check whether a task is due within N days
due_within() {
    local task_id="$1"
    local n="$2"
    local status=$(get_task_field "$task_id" 5)
    local due=$(get_task_field "$task_id" 6)

    if [ "$status" = "Completed" ] || [ -z "$due" ]
    then
        return 1
    fi

    local days=$(days_between "$REF_DATE" "$due")

    if [ "$days" -ge 0 ] && [ "$days" -le "$n" ]
    then
        return 0
    fi

    return 1
}

# Check whether a task is blocked
is_blocked() {
    local task_id="$1"
    local status=$(get_task_field "$task_id" 5)

    if [ "$status" = "Completed" ] || [ -z "$status" ]
    then
        return 1
    fi

    if [ -n "$(list_blockers "$task_id")" ]
    then
        return 0
    fi

    return 1
}

# List blocking dependencies and their statuses
list_blockers() {
    local task_id="$1"
    local deps=$(get_task_field "$task_id" 8)
    local dep
    local status
    local -a dep_array

    if [ "$deps" = "-" ] || [ -z "$deps" ]
    then
        return 0
    fi

    IFS=',' read -r -a dep_array <<< "$deps"

    for dep in "${dep_array[@]}"
    do
        status=$(get_task_field "$dep" 5)

        if [ "$status" != "Completed" ]
        then
            echo "$dep|$status"
        fi
    done

    return 0
}

# List tasks that depend on a given task
list_dependents() {
    local task_id="$1"

    awk -F'|' -v id="$task_id" '
    $1 != id {
        n = split($8, deps, ",")
        for (i = 1; i <= n; i++) {
            if (deps[i] == id) {
                print $1
                break
            }
        }
    }' "$TASKS_FILE"
}


# Phase 2: Services 6-11

# Service 6 helper: Display filtered and sorted tasks
display_tasks() {
    local project_filter="$1"
    local status_filter="$2"
    local tid project title priority status due
    local category deps recurrence created completed
    local rank blocked rows

    rows=$(
        while IFS='|' read -r tid project title priority status due category deps recurrence created completed
        do
            if [ -z "$tid" ]
            then
                continue
            fi

            if [ -n "$project_filter" ] && [ "$project" != "$project_filter" ]
            then
                continue
            fi

            if [ -n "$status_filter" ] && [ "$status" != "$status_filter" ]
            then
                continue
            fi

            rank=$(priority_rank "$priority")
            blocked=""

            if is_blocked "$tid"
            then
                blocked="[BLOCKED]"
            fi

            printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$rank" "$due" "$tid" "$project" "$title" \
                "$priority" "$status" "$category" "$blocked"

        # Sort by priority first, then by due date
        done < "$TASKS_FILE" | sort -t'|' -k1,1n -k2,2
    )

    if [ -z "$rows" ]
    then
        echo "No matching tasks."
        return 0
    fi

    printf '%-6s %-8s %-30s %-8s %-12s %-12s %-12s %s\n' \
        ID PROJECT TITLE PRIORITY STATUS DUE_DATE CATEGORY BLOCKED

    while IFS='|' read -r rank due tid project title priority status category blocked
    do
        printf '%-6s %-8s %-30.30s %-8s %-12s %-12s %-12s %s\n' \
            "$tid" "$project" "$title" "$priority" "$status" \
            "$due" "$category" "$blocked"

    done <<< "$rows"
}

# Service 6: List Tasks
list_tasks() {
    local project_filter
    local status_filter

    while true
    do
        echo "Project ID (Enter for all projects):"
        IFS= read -r project_filter || return 1
        project_filter=$(trim "$project_filter")
        [ -z "$project_filter" ] && break
        project_filter=$(validate_project_id "$project_filter") && break
    done

    while true
    do
        echo "Status (Pending/In-Progress/Completed, Enter for all):"
        IFS= read -r status_filter || return 1
        status_filter=$(trim "$status_filter")
        [ -z "$status_filter" ] && break
        status_filter=$(validate_status "$status_filter") && break
    done

    display_tasks "$project_filter" "$status_filter"
}

# Service 7: Search Tasks
search_tasks() {
    local choice keyword
    local tid project title priority status due
    local category deps recurrence created completed
    local count=0

    while true
    do
        echo "1) Search by title"
        echo "2) Search by category"
        echo "3) Search by priority"
        echo "0) Back"

        IFS= read -r choice || return 1
        choice=$(trim "$choice")

        case "$choice" in
            1)
                keyword=$(ask_until_valid "Enter title keyword: " validate_title) || return 1
                break
                ;;
            2)
                keyword=$(ask_until_valid "Enter category: " validate_category) || return 1
                break
                ;;
            3)
                keyword=$(ask_until_valid "Enter priority: " validate_priority) || return 1
                break
                ;;
            0)
                return 0
                ;;
            *)
                err "Invalid choice"
                ;;
        esac
    done

    printf '%-6s %-8s %-30s %-8s %-12s %-12s %s\n' \
        ID PROJECT TITLE PRIORITY STATUS DUE_DATE CATEGORY

    while IFS='|' read -r tid project title priority status due category deps recurrence created completed
    do
        if [ -z "$tid" ]
        then
            continue
        fi

        case "$choice" in
            1)
                if ! printf '%s\n' "$title" | grep -qiF -- "$keyword"
                then
                    continue
                fi
                ;;
            2)
                if [ "$category" != "$keyword" ]
                then
                    continue
                fi
                ;;
            3)
                if [ "$priority" != "$keyword" ]
                then
                    continue
                fi
                ;;
        esac

        printf '%-6s %-8s %-30.30s %-8s %-12s %-12s %s\n' \
            "$tid" "$project" "$title" "$priority" "$status" "$due" "$category"

        count=$((count + 1))

    done < "$TASKS_FILE"

    echo "Matching tasks: $count"
}

# Service 8: Deadline View
deadline_view() {
    local group tid project title priority status due
    local category deps recurrence created completed
    local days count

    # Display all groups in the menu or one group in CLI mode
    local -a groups=(overdue today week)

    if [ "$#" -gt 0 ]
    then
        groups=("$1")
    fi

    for group in "${groups[@]}"
    do
        case "$group" in
            overdue)
                echo "===== Overdue ====="
                ;;
            today)
                echo "===== Due Today ====="
                ;;
            week)
                echo "===== Due in the Next 7 Days ====="
                ;;
        esac

        count=0

        while IFS='|' read -r tid project title priority status due category deps recurrence created completed
        do
            if [ -z "$tid" ] || [ "$status" = "Completed" ]
            then
                continue
            fi

            days=$(days_between "$REF_DATE" "$due")

            case "$group" in
                overdue)
                    if is_overdue "$tid"
                    then
                        printf '%s | %s | %s | %s day(s) overdue\n' \
                            "$tid" "$title" "$due" "$((-days))"
                        count=$((count + 1))
                    fi
                    ;;
                today)
                    if [ "$days" -eq 0 ]
                    then
                        printf '%s | %s | %s\n' \
                            "$tid" "$title" "$due"
                        count=$((count + 1))
                    fi
                    ;;
                week)
                    if due_within "$tid" 7 && [ "$days" -gt 0 ]
                    then
                        printf '%s | %s | %s | %s day(s) left\n' \
                            "$tid" "$title" "$due" "$days"
                        count=$((count + 1))
                    fi
                    ;;
            esac

        done < <(sort -t'|' -k6,6 "$TASKS_FILE")

        if [ "$count" -eq 0 ]
        then
            echo "No tasks."
        fi

        echo ""
    done
}

# Service 9: Blocked Tasks Report
blocked_tasks_report() {
    local tid project title priority status due
    local category deps recurrence created completed
    local blockers bid bstatus
    local count=0

    echo "===== Blocked Tasks Report ====="

    while IFS='|' read -r tid project title priority status due category deps recurrence created completed
    do
        if [ -z "$tid" ]
        then
            continue
        fi

        if is_blocked "$tid"
        then
            printf '%s | %s | %s\n' "$tid" "$title" "$status"

            blockers=$(list_blockers "$tid")

            while IFS='|' read -r bid bstatus
            do
                printf '  Blocked by: %s (%s)\n' "$bid" "$bstatus"

            done <<< "$blockers"

            count=$((count + 1))
        fi

    done < "$TASKS_FILE"

    if [ "$count" -eq 0 ]
    then
        echo "No blocked tasks."
    fi
}

# Service 10: Project Progress Report
project_progress_report() {
    local pid name owner created project_status
    local tid project title priority status due
    local category deps recurrence task_created completed
    local total pending in_progress done_count overdue
    local percentage filled bar i

    echo "===== Project Progress Report ($REF_DATE) ====="

    while IFS='|' read -r pid name owner created project_status
    do
        if [ -z "$pid" ]
        then
            continue
        fi

        total=0
        pending=0
        in_progress=0
        done_count=0
        overdue=0

        while IFS='|' read -r tid project title priority status due category deps recurrence task_created completed
        do
            if [ -z "$tid" ] || [ "$project" != "$pid" ]
            then
                continue
            fi

            total=$((total + 1))

            case "$status" in
                Pending)
                    pending=$((pending + 1))
                    ;;
                In-Progress)
                    in_progress=$((in_progress + 1))
                    ;;
                Completed)
                    done_count=$((done_count + 1))
                    ;;
            esac

            if is_overdue "$tid"
            then
                overdue=$((overdue + 1))
            fi

        done < "$TASKS_FILE"

        percentage=0

        if [ "$total" -gt 0 ]
        then
            percentage=$((done_count * 100 / total))
        fi

        # Build the 10-character progress bar
        filled=$((percentage / 10))
        bar=""

        for ((i=0; i<10; i++))
        do
            if [ "$i" -lt "$filled" ]
            then
                bar="${bar}#"
            else
                bar="${bar}-"
            fi
        done

        printf '%s %s [%s] %s%% %s/%s done (Pending %s, In-Progress %s) Overdue: %s\n' \
            "$pid" "$name" "$bar" "$percentage" \
            "$done_count" "$total" "$pending" "$in_progress" "$overdue"

    done < "$PROJECTS_FILE"
}

# Service 11: Statistics Summary
statistics_summary() {
    local tid project title priority status due
    local category deps recurrence created completed
    local total=0 pending=0 in_progress=0 done_count=0
    local high=0 medium=0 low=0
    local recent=0 on_time=0 late=0
    local percentage=0 days

    while IFS='|' read -r tid project title priority status due category deps recurrence created completed
    do
        if [ -z "$tid" ]
        then
            continue
        fi

        total=$((total + 1))

        case "$status" in
            Pending)
                pending=$((pending + 1))
                ;;
            In-Progress)
                in_progress=$((in_progress + 1))
                ;;
            Completed)
                done_count=$((done_count + 1))
                ;;
        esac

        case "$priority" in
            High)
                high=$((high + 1))
                ;;
            Medium)
                medium=$((medium + 1))
                ;;
            Low)
                low=$((low + 1))
                ;;
        esac

        if [ "$status" = "Completed" ]
        then
            # Count completions within the last seven calendar days
            days=$(days_between "$completed" "$REF_DATE")

            if [ "$days" -ge 0 ] && [ "$days" -lt 7 ]
            then
                recent=$((recent + 1))
            fi

            if [ "$(days_between "$completed" "$due")" -ge 0 ]
            then
                on_time=$((on_time + 1))
            else
                late=$((late + 1))
            fi
        fi

    done < "$TASKS_FILE"

    if [ "$total" -gt 0 ]
    then
        percentage=$((done_count * 100 / total))
    fi

    echo "===== Statistics Summary ====="
    echo "Total tasks: $total"

    echo ""
    echo "By Status:"
    echo "Pending: $pending"
    echo "In-Progress: $in_progress"
    echo "Completed: $done_count"

    echo ""
    echo "By Priority:"
    echo "High: $high"
    echo "Medium: $medium"
    echo "Low: $low"

    echo ""
    echo "By Category:"

    awk -F'|' 'NF > 0 {print $7}' "$TASKS_FILE" | sort | uniq -c

    echo ""
    echo "Overall completion: $percentage%"
    echo "Completed in the last 7 days: $recent"
    echo "Completed on time: $on_time"
    echo "Completed late: $late"
}


# Phase 3: Integration

# Startup Deadline Alert
startup_alert() {
    local tid project title priority status due
    local category deps recurrence created completed
    local overdue=0 upcoming=0

    while IFS='|' read -r tid project title priority status due category deps recurrence created completed
    do
        if [ -z "$tid" ]
        then
            continue
        fi

        if is_overdue "$tid"
        then
            overdue=$((overdue + 1))
        elif due_within "$tid" 2
        then
            upcoming=$((upcoming + 1))
        fi

    done < "$TASKS_FILE"

    if [ "$overdue" -gt 0 ] || [ "$upcoming" -gt 0 ]
    then
        printf '*** %s task(s) OVERDUE, %s task(s) due within 2 days. Choose service 8 for details. ***\n' \
            "$overdue" "$upcoming"
    fi
}

# Main interactive menu
main_menu() {
    local choice

    startup_alert

    while true
    do
        echo ""
        echo "===== Task & Project Manager ====="
        echo "1) Manage Projects"
        echo "2) Add Task"
        echo "3) Update Task"
        echo "4) Change Task Status"
        echo "5) Delete Task"
        echo "6) List Tasks"
        echo "7) Search Tasks"
        echo "8) Deadline View"
        echo "9) Blocked Tasks Report"
        echo "10) Project Progress Report"
        echo "11) Statistics Summary"
        echo "12) Export Completed Tasks"
        echo "13) Activity History"
        echo "0) Exit"

        printf 'Enter your choice: '
        IFS= read -r choice || return 0
        choice=$(trim "$choice")

        case "$choice" in
            1) manage_projects ;;
            2) add_task ;;
            3) update_task ;;
            4) change_status ;;
            5) delete_task ;;
            6) list_tasks ;;
            7) search_tasks ;;
            8) deadline_view ;;
            9) blocked_tasks_report ;;
            10) project_progress_report ;;
            11) statistics_summary ;;
            12) export_completed ;;
            13) activity_history ;;
            0) return 0 ;;
            *) err "Invalid choice" ;;
        esac
    done
}

# Display command-line usage
show_usage() {
    echo "Usage:"
    echo "  ./taskman.sh"
    echo "  ./taskman.sh -h"
    echo "  ./taskman.sh [-f DIR] [-t DATE] ACTION"
    echo ""
    echo "Actions:"
    echo "  -l all|overdue|today|week|blocked"
    echo "  -R  Project Progress Report"
    echo "  -n  Notification mode"
}

# Parse command-line options and execute one action
parse_cli() {
    local opt action="" view=""
    local action_count=0
    local ref_arg="" ref_given=0
    local OPTIND=1 OPTARG

    if [ "$#" -eq 0 ]
    then
        resolve_ref_date
        init_data_dir || return 1
        main_menu
        return 0
    fi

    if [ "$#" -eq 1 ] && [ "$1" = "-h" ]
    then
        show_usage
        return 0
    fi

    while getopts ":hf:t:l:Rn" opt
    do
        case "$opt" in
            f)
                DATA_DIR="$OPTARG"
                ;;
            t)
                ref_arg="$OPTARG"
                ref_given=1
                ;;
            l)
                action="list"
                view="$OPTARG"
                action_count=$((action_count + 1))
                ;;
            R)
                action="progress"
                action_count=$((action_count + 1))
                ;;
            n)
                action="notification"
                action_count=$((action_count + 1))
                ;;
            h)
                err "-h must be used alone"
                return 1
                ;;
            :)
                err "Missing argument for -$OPTARG"
                return 1
                ;;
            \?)
                err "Unknown option: -$OPTARG"
                return 1
                ;;
        esac
    done

    shift $((OPTIND - 1))

    if [ "$#" -ne 0 ] || [ "$action_count" -ne 1 ]
    then
        err "Exactly one action is required"
        return 1
    fi

    if [ "$action" = "list" ]
    then
        case "$view" in
            all|overdue|today|week|blocked)
                ;;
            *)
                err "Invalid view: $view"
                return 2
                ;;
        esac
    fi

    if [ "$ref_given" -eq 1 ]
    then
        resolve_ref_date "$ref_arg"
    else
        resolve_ref_date
    fi

    init_data_dir || return 1

    case "$action" in
        list)
            case "$view" in
                all)
                    display_tasks "" ""
                    ;;
                overdue|today|week)
                    deadline_view "$view"
                    ;;
                blocked)
                    blocked_tasks_report
                    ;;
            esac
            ;;
        progress)
            project_progress_report
            ;;
        notification)
            notification_mode
            ;;
    esac
}
# Generate existing and new deadline notifications
build_notifications() {
    local tid project title priority status due
    local category deps recurrence created completed
    local timestamp days
    local count=0

    awk '1' "$NOTIF_LOG"

    timestamp="$REF_DATE $(date +%T)"

    while IFS='|' read -r tid project title priority status due category deps recurrence created completed
    do
        if [ -z "$tid" ]
        then
            continue
        fi

        if is_overdue "$tid"
        then
            days=$(days_between "$due" "$REF_DATE")

            printf '[%s] OVERDUE %s "%s" (%s) - %s day(s) overdue\n' \
                "$timestamp" "$tid" "$title" "$project" "$days"

            count=$((count + 1))

        elif due_within "$tid" 2
        then
            days=$(days_between "$REF_DATE" "$due")

            printf '[%s] DUE-SOON %s "%s" (%s) - due in %s day(s)\n' \
                "$timestamp" "$tid" "$title" "$project" "$days"

            count=$((count + 1))
        fi

    done < "$TASKS_FILE"

    if [ "$count" -eq 0 ]
    then
        printf '[%s] OK - no overdue or upcoming tasks.\n' \
            "$timestamp"
    fi
}

# Safely update the notification log
notification_mode() {
    safe_write "$NOTIF_LOG" build_notifications
}
parse_cli "$@"
