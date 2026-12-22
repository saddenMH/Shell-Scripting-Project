# Bash Task Manager

A command-line task management application written in Bash. It stores project and task information in text files and supports managing tasks, tracking deadlines, and handling task-related notifications.

## Features

- Create and manage projects and tasks.
- Assign unique project and task IDs using a counters file.
- Track task status and completion.
- Handle task dependencies and blocked tasks.
- Support recurring tasks.
- Identify tasks due today, coming due, or overdue.
- Generate deadline notifications using optional cron scheduling.
- Record activity and notification history.
- Update data files using safe file-update operations.
- Accept command-line arguments in addition to the interactive interface.

## Requirements

- Bash
- Standard utilities: `awk`, `sort`, and `date`.
- Linux or Windows Subsystem for Linux (WSL) recommended.
- Cron is optional for scheduled notifications.

## Project Structure

```text
.
├── taskman.sh
├── crontab.txt
├── README.md
└── data/
    ├── projects.txt
    ├── tasks.txt
    └── counters.txt
```

The application may also generate:

```text
activity.log
notifications.log
```

## How to Run

1. Open a terminal in the project directory.
2. Give the script execution permission:

```bash
chmod +x taskman.sh
```

3. Run the application:

```bash
./taskman.sh
```

The script also supports command-line arguments. Refer to `taskman.sh` for the available arguments and their expected format.

## Data Files

- `projects.txt`: Stores project records.
- `tasks.txt`: Stores task records.
- `counters.txt`: Stores the last-used project and task IDs.
- `activity.log`: Stores activity history.
- `notifications.log`: Stores notification history.

The text files use the delimiters and field order expected by the script. Do not change their format manually unless the corresponding code is also updated.

## Scheduled Notifications (Optional)

The project may include `crontab.txt` for scheduled deadline checks.

Review the file and replace any example paths with the full path to your own `taskman.sh`.

To install valid cron entries:

```bash
crontab crontab.txt
```

To view installed cron entries:

```bash
crontab -l
```

Cron is optional. The application can also be run manually.

## Notes

- Keep `taskman.sh` and the `data/` directory together.
