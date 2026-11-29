$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$local = Join-Path $project '.local'
$config = Join-Path $local 'ios-local.env'
if (-not (Test-Path -LiteralPath $config)) {
    throw 'Сначала запустите prepare-local-ios.ps1 с локальным IPv4-адресом.'
}
$settings = @{}
Get-Content -LiteralPath $config | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { $settings[$matches[1]] = $matches[2] }
}
$address = ([System.Uri]$settings['PUBLIC_BASE_URL']).Host
if (-not (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -eq $address })) {
    throw 'Локальный IP изменился. Сертификат нужно подготовить для нового адреса.'
}
if (Get-NetTCPConnection -LocalPort 58001 -State Listen -ErrorAction SilentlyContinue) {
    throw 'Порт 58001 уже занят.'
}
foreach ($port in @(55432, 56379)) {
    if (-not (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)) {
        throw "Не запущена локальная база или очередь: порт $port недоступен."
    }
}
$runner = Join-Path $local 'run-ios-api.ps1'
@'
$project = Split-Path -Parent $PSScriptRoot
Set-Location $project
Get-Content '.local\ios-local.env' | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') {
        [Environment]::SetEnvironmentVariable($matches[1], $matches[2], 'Process')
    }
}
$env:TEMP = Join-Path $project '.tmp'
$env:TMP = $env:TEMP
$address = ([System.Uri]$env:PUBLIC_BASE_URL).Host
& '.\.venv\Scripts\python.exe' -m uvicorn app.main:app --host $address --port 58001 --no-access-log --ssl-keyfile '.local\ios-local-server-key.pem' --ssl-certfile '.local\ios-local-server.pem'
'@ | Set-Content -LiteralPath $runner -Encoding UTF8
$process = Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$runner) `
    -WorkingDirectory $project -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $local 'logs\ios-api.log') `
    -RedirectStandardError (Join-Path $local 'logs\ios-api-error.log') -PassThru
$ready = $false
for ($attempt = 0; $attempt -lt 20; $attempt++) {
    Start-Sleep -Milliseconds 500
    if (Get-NetTCPConnection -LocalAddress $address -LocalPort 58001 -State Listen `
        -ErrorAction SilentlyContinue) {
        $ready = $true
        break
    }
    if ($process.HasExited) { break }
}
if (-not $ready) {
    throw 'API не начал слушать порт. Проверьте .local/logs/ios-api-error.log.'
}
Write-Host "API слушает локальную сеть: $($settings['PUBLIC_BASE_URL'])"
Write-Host 'Для проверки сети и доверия сертификату требуется iPhone.'
