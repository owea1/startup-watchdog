# Startup Watchdog

See what starts and runs on your Windows PC, in plain language, and what changed since you last looked.

You run one small script. It opens a searchable page in your browser listing your startup items, services, scheduled tasks and running programs, with where each one lives, who published it and what it does. From the second run on, anything new, changed or gone is listed at the top.

## How to use it

1. Download the files and extract them to a folder.
2. Double-click `Run.cmd`.
3. Run it again whenever you like, for example after installing something.

It is written for Windows 10 and 11 and uses the PowerShell that comes with them. There is nothing to install.

To see everything, right-click `Run.cmd` and choose **Run as administrator**. This is optional. The two modes keep separate records, because an administrator can see more.

If Windows warns you about the downloaded file, that is expected for an unsigned script. You can read all of it in `StartupWatchdog.ps1` before running it.

## What it does and does not do

- **It only looks.** It never stops, disables or deletes your programs or settings.
- **It sends nothing.** The script makes no network requests, and the report page is blocked from making any. Windows itself may go online when it checks a digital signature. The only links out are the VirusTotal ones, and they do nothing until you click.
- **It writes to one folder:** `%LOCALAPPDATA%\StartupWatchdog`. That holds the last run and your 30 newest reports. Delete it to start fresh.
- **It is not an antivirus.** A note on an item means "worth a look", not "dangerous", and no note does not mean "safe".
- **It does not list everything.** Drivers and browser extensions, for example, are not included. Microsoft's [Autoruns](https://learn.microsoft.com/sysinternals/downloads/autoruns) covers many more locations.

`Run.cmd` uses PowerShell's `-ExecutionPolicy Bypass` option so that the script can start. It applies to that one run and does not change your settings.

Reports contain your user name, program list and full commands, which sometimes include private details. Check a report before you share it.

## How changes are found

Version numbers in names and paths are ignored, so a normal app update does not show up as a change. Running programs come and go, so they are listed separately, the first time each one is seen.

## VirusTotal links

New, changed and first-seen items have a **Look up on VirusTotal** link where the file can be read. It looks up the file's SHA-256 fingerprint. The file is not uploaded, but VirusTotal sees which fingerprint you looked up.

- "Not found" means nobody has submitted that exact file. It does not mean the file is safe or dangerous.
- One or two detections out of many can be a false alarm. No detections is a good sign, not a guarantee.
- Items that run through a shared Windows tool, such as PowerShell, have no link. The result would describe the tool, not what it was told to run.

## Add or improve a description

Items nobody has described are marked "Unknown" rather than guessed at. Descriptions are in `descriptions.json`, which you can edit in any text editor:

- `windows`: files that are part of Windows. Used only when Microsoft signed the file, or when Windows hides its location.
- `apps`: other programs, by file name in lower case.
- `services`: Windows services, by internal name.

## Licence

MIT. See `LICENSE`.
