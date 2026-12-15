# Windows Server Daily Tasks

A PowerShell script that gathers system information from a Windows Server and saves it to a text report.

## What it reports
- Timestamp and hostname
- System uptime
- Domain controller status
- DNS service status
- Disk space and memory
- Event log errors
- Recently created users, locked-out accounts, and recently disabled users

## How to run
1. Open PowerShell as Administrator.
2. Go to the folder that contains the script.
3. Run:
   `powershell -ExecutionPolicy Bypass -File .\XX-dailytasks.ps1`

The report prints to the screen and is saved as a `.txt` file in the same folder.
