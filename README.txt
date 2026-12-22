Task & Project Manager
ENCS3130 - Linux Laboratory
Group members: Aseel and Sadeen

Running the program:
./taskman.sh

Command-line help:
./taskman.sh -h

Cron Configuration:
The script runs automatically every day at 08:00.
Cron has a limited PATH and a different working directory.
Absolute script paths and script-relative data paths
are used to ensure correct execution.

Cron was tested using a two-minute interval.
Seven notification entries were generated automatically.
The schedule was then changed to daily at 08:00.

Aseel's Test Cases:
Reference date: 2026-12-17
Dataset: T016-T030

1. ./taskman.sh -h
Expected: Display usage information.

2. ./taskman.sh -t 2026-12-17 -l today
Expected: 2 tasks.

3. ./taskman.sh -t 2026-12-17 -l week
Expected: 7 upcoming tasks.

4. ./taskman.sh -t 2026-12-17 -l blocked
Expected: 4 blocked tasks and their dependencies.

5. ./taskman.sh -t 2026-12-17 -l all
Expected: 15 tasks sorted by priority and due date.

6. ./taskman.sh -t 2026-12-17 -R
Expected: P001 at 12%, P002 at 14%, P003 at 0%.

7. ./taskman.sh -t 2026-12-17 -n
Expected: 7 new notification entries.

8. Menu option 11
Expected: 15 tasks, 10 pending, 3 in-progress,
2 completed, 13% overall completion,
1 completed on time and 1 completed late.

9. Run without options.
Expected: Startup alert and interactive menu.

10. Search by title: report
Expected: T016 and T019 (2 matches).

11. ./taskman.sh -t 2026-02-30 -R
Expected: Exit code 2.

12. ./taskman.sh -l invalid
Expected: Exit code 2.

13. ./taskman.sh -R -n
Expected: Exit code 1.

14. ./taskman.sh -x
Expected: Exit code 1.
