param(
    [Parameter(Mandatory = $true)]
    [string]$Address
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$local = Join-Path $project '.local'
$parsed = $null
if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$parsed) -or
    $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
    throw 'Укажите локальный IPv4-адрес компьютера.'
}
$octets = $parsed.GetAddressBytes()
$isPrivate = $octets[0] -eq 10 -or
    ($octets[0] -eq 172 -and $octets[1] -ge 16 -and $octets[1] -le 31) -or
    ($octets[0] -eq 192 -and $octets[1] -eq 168)
if (-not $isPrivate -or -not (Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -eq $Address })) {
    throw 'Адрес должен быть частным IPv4-адресом этого компьютера.'
}
$config = Join-Path $local 'config.env'
if (-not (Test-Path -LiteralPath $config)) {
    throw 'Сначала настройте локальный backend: отсутствует .local/config.env.'
}
$caKey = Join-Path $local 'ios-local-ca-key.pem'
$caCert = Join-Path $local 'ios-local-ca.pem'
$serverKey = Join-Path $local 'ios-local-server-key.pem'
$serverCert = Join-Path $local 'ios-local-server.pem'
$publicCert = Join-Path $local 'ios-local-ca.cer'
$files = @($caKey, $caCert, $serverKey, $serverCert, $publicCert)
if ($files | Where-Object { Test-Path -LiteralPath $_ }) {
    throw 'Локальные сертификаты уже существуют. Новые не созданы, чтобы не затереть прежние.'
}
$openssl = Get-Command openssl.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if ($openssl) {
    $executable = $openssl.Source
} else {
    $executable = 'C:\Program Files\Git\mingw64\bin\openssl.exe'
}
if (-not (Test-Path -LiteralPath $executable)) {
    throw 'Не найден OpenSSL.'
}
$extensions = Join-Path $local 'ios-local-server.ext'
$csr = Join-Path $local 'ios-local-server.csr'
@"
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:$Address
"@ | Set-Content -LiteralPath $extensions -Encoding ASCII
$previousErrorPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& $executable req -quiet -x509 -newkey rsa:2048 -sha256 -nodes -days 365 `
    -keyout $caKey -out $caCert -subj '/CN=Sonora Local Test CA' `
    -addext 'basicConstraints=critical,CA:TRUE' `
    -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Не удалось создать локальный центр сертификации.' }
& $executable req -quiet -newkey rsa:2048 -sha256 -nodes -keyout $serverKey -out $csr `
    -subj '/CN=Sonora Local Test' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Не удалось создать запрос сертификата.' }
& $executable x509 -req -in $csr -CA $caCert -CAkey $caKey -CAcreateserial `
    -out $serverCert -days 90 -sha256 -extfile $extensions 2>&1 | Out-Null
$signExitCode = $LASTEXITCODE
$ErrorActionPreference = $previousErrorPreference
if ($signExitCode -ne 0) { throw 'Не удалось подписать сертификат сервера.' }
& $executable x509 -in $caCert -outform DER -out $publicCert
if ($LASTEXITCODE -ne 0) { throw 'Не удалось подготовить сертификат для iPhone.' }
$values = Get-Content -LiteralPath $config | Where-Object { $_ -notmatch '^PUBLIC_BASE_URL=' }
$values += "PUBLIC_BASE_URL=https://${Address}:58001"
[System.IO.File]::WriteAllLines((Join-Path $local 'ios-local.env'), $values)
Write-Host "Адрес для приложения: https://${Address}:58001"
Write-Host "Публичный сертификат для iPhone: $publicCert"
Write-Host 'Секретный ключ центра сертификации остаётся на компьютере.'
