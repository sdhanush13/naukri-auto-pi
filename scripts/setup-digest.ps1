<#
.SYNOPSIS
  Set up the Naukri daily summary (email + Telegram) on the Pi from this laptop.

.DESCRIPTION
  Asks for your Gmail address and Telegram chat id here, copies scripts/setup-digest.sh to the
  Pi, then opens an interactive SSH session in which the Pi asks for:
    - your Pi sudo password,
    - the Gmail App Password   (hidden input, stored encrypted on the Pi),
    - the Telegram bot token   (hidden input, stored encrypted on the Pi).
  The secrets are typed straight into the Pi's prompts: they are never held by this script,
  passed as arguments or written to any file on Windows.

  Before running:
    1. Gmail: turn on 2-Step Verification, then create an App Password at
       https://myaccount.google.com/apppasswords
    2. Telegram: message @BotFather, send /newbot, copy the token; send your new bot any
       message ("hi"); get your chat id from @userinfobot.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scripts\setup-digest.ps1
  powershell -ExecutionPolicy Bypass -File .\scripts\setup-digest.ps1 -PiHost rpi-auto
#>
param(
  [string]$PiHost = '192.168.88.21',
  [string]$PiUser = 'dhanush'
)
$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$remoteScript = Join-Path $here 'setup-digest.sh'
if (-not (Test-Path $remoteScript)) { throw "missing $remoteScript" }
if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) { throw 'ssh not found: install the Windows OpenSSH client' }

$defaultEmail = 'sdhanush13@gmail.com'
$email = Read-Host "Gmail address to send from and to [$defaultEmail]"
if ([string]::IsNullOrWhiteSpace($email)) { $email = $defaultEmail }
$email = $email.Trim()
if ($email -notmatch '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$') { throw "'$email' is not an email address" }

do {
  $chat = (Read-Host 'Telegram chat id (the number @userinfobot gives you)').Trim()
  if ($chat -notmatch '^-?\d+$') { Write-Host 'The chat id is a number, e.g. 123456789. Try again.' -ForegroundColor Yellow }
} until ($chat -match '^-?\d+$')

$target = "$PiUser@$PiHost"
Write-Host "==> checking $target" -ForegroundColor Cyan
& ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new $target 'hostname' | Out-Host
if ($LASTEXITCODE -ne 0) {
  throw "cannot reach $target. Find the Pi's address with: ssh $PiUser@rpi-auto hostname -I, then pass -PiHost <ip>"
}

Write-Host '==> copying setup-digest.sh to the Pi' -ForegroundColor Cyan
& scp -q $remoteScript "${target}:naukri-auto-pi/scripts/setup-digest.sh"
if ($LASTEXITCODE -ne 0) { throw 'scp failed' }

Write-Host '==> starting setup on the Pi (answer its prompts below)' -ForegroundColor Cyan
# -t gives the Pi a terminal, so sudo and the hidden secret prompts work. Email and chat id were
# validated above, so they are safe to pass as arguments (neither is a secret).
& ssh -t $target "bash ~/naukri-auto-pi/scripts/setup-digest.sh '$email' '$chat'"
if ($LASTEXITCODE -ne 0) { throw "setup on the Pi failed (exit $LASTEXITCODE)" }
Write-Host '==> done. The summary is sent on the digest.schedule in config.json (default weekdays 12:00).' -ForegroundColor Green
