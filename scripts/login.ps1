#requires -Version 5.1
<#
.SYNOPSIS
    Ejecuta el login de dos pasos (password + 2FA) y devuelve el JWT.

.DESCRIPTION
    Paso 1: POST /api/v1/auth/login  -> 202 + challengeId
    Paso 2: lee el codigo de 6 digitos desde los logs de users-service
            (MAIL_MODE=console) y POST /api/v1/auth/2fa/verify -> 200 + JWT.

    El token se escribe en la salida (stdout) para poder asignarlo:
        $token = ./scripts/login.ps1 -Identifier mgomez -Password 'ClaveSegura2026!'

.PARAMETER Identifier
    Username o email.

.PARAMETER Password
    Password en texto plano (solo para la demo local).

.PARAMETER BaseUrl
    URL del microservicio de Usuarios. Default: http://localhost:3001

.PARAMETER ServiceName
    Servicio de docker compose del que se leen los logs. Default: users-service

.PARAMETER TimeoutSeconds
    Tiempo maximo de espera del codigo en los logs. Default: 30

.PARAMETER AsObject
    Devuelve el objeto completo de /2fa/verify en lugar de solo el token.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Identifier,

    [Parameter(Mandatory = $true)]
    [string]$Password,

    [string]$BaseUrl = 'http://localhost:3001',

    [string]$ServiceName = 'users-service',

    [int]$TimeoutSeconds = 30,

    [switch]$AsObject
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$composeFile = Join-Path $repoRoot 'docker-compose.yml'

function Invoke-JsonPost {
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [Parameter(Mandatory = $true)][hashtable]$Body
    )

    Invoke-RestMethod `
        -Method Post `
        -Uri $Uri `
        -ContentType 'application/json' `
        -Body ($Body | ConvertTo-Json -Depth 8 -Compress)
}

# Solo se leen los codigos emitidos despues de este instante, para no
# reutilizar el codigo de un login anterior de otro usuario.
$loginStartedAt = (Get-Date).ToUniversalTime().AddSeconds(-2).ToString('yyyy-MM-ddTHH:mm:ssZ')

$login = Invoke-JsonPost `
    -Uri "$BaseUrl/api/v1/auth/login" `
    -Body @{ identifier = $Identifier; password = $Password }

if (-not $login.challengeId) {
    throw "El login no devolvio challengeId. Respuesta: $($login | ConvertTo-Json -Compress)"
}

Write-Host "[login] Paso 1 OK. challengeId=$($login.challengeId) destino=$($login.emailHint)"

$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$code = $null

while ((Get-Date) -lt $deadline -and -not $code) {
    $match = & docker compose -f $composeFile --project-directory $repoRoot logs --no-color --since $loginStartedAt $ServiceName 2>$null |
        Select-String -Pattern 'codigo=(\d{6})' |
        Select-Object -Last 1

    if ($match) {
        $regex = [regex]::Match($match.Line, 'codigo=(\d{6})')
        if ($regex.Success) {
            $code = $regex.Groups[1].Value
        }
    }

    if (-not $code) {
        Start-Sleep -Milliseconds 1000
    }
}

if (-not $code) {
    throw "No se encontro un codigo de 6 digitos en los logs de '$ServiceName'. Verifique MAIL_MODE=console y que el contenedor este corriendo."
}

Write-Host "[login] Codigo 2FA leido de los logs: $code"

$verify = Invoke-JsonPost `
    -Uri "$BaseUrl/api/v1/auth/2fa/verify" `
    -Body @{ challengeId = $login.challengeId; code = $code }

if (-not $verify.accessToken) {
    throw "El paso 2FA no devolvio accessToken."
}

Write-Host "[login] Paso 2 OK. Token emitido para $($verify.user.username) roles=$($verify.user.roles -join ',')"

if ($AsObject) {
    return $verify
}

return $verify.accessToken
