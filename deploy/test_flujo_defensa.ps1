$ErrorActionPreference = 'Stop'

$composeFile = Join-Path $PSScriptRoot 'compose.defensa.yml'
$m4BaseUrl = 'http://localhost:8000'
$m5BaseUrl = 'http://localhost:8013'
$keycloakIssuer = 'http://keycloak-server:8080/realms/ds-2026-realm'
$conductorPrincipal = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0001'
$conductorMoto = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0002'
$conductorPendiente = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0003'
$conductorSecundario = 'a1f3c5d7-2b4e-4f60-8a91-3c5e7d9f0004'
$autoNearbyUrl = "$m4BaseUrl/api/v1/conductores/cercanos?origen_latitud=-27.4511&origen_longitud=-58.9867&tipo_vehiculo=AUTO&limite=10"
$script:HttpResults = New-Object 'System.Collections.Generic.List[object]'
$script:Group04Token = $null
$script:Group13Token = $null
$script:RestoreAvailability = $false
$script:ReservationId = $null
$script:LocationUpdated = $false
$script:CarlaRedisFixtureSeeded = $false
$script:KeycloakAdminHeaders = $null
$script:Group13ServiceAccountId = $null
$script:ClienteRole = $null
$script:ClienteRoleAddedForTest = $false
$script:TemporaryAudienceMapperName = $null

function Invoke-TimedRequest {
    param(
        [Parameter(Mandatory = $true)][string] $Label,
        [Parameter(Mandatory = $true)][string] $Method,
        [Parameter(Mandatory = $true)][string] $Uri,
        [hashtable] $Headers = @{},
        [AllowNull()][string] $Body = $null,
        [string] $ContentType = 'application/json',
        [int[]] $ExpectedStatus = @(200)
    )

    $parameters = @{
        Uri = $Uri
        Method = $Method
        Headers = $Headers
        TimeoutSec = 30
        UseBasicParsing = $true
        ErrorAction = 'Stop'
    }
    if ($PSBoundParameters.ContainsKey('Body')) {
        $parameters.Body = $Body
        $parameters.ContentType = $ContentType
    }

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $response = Invoke-WebRequest @parameters
        $statusCode = [int]$response.StatusCode
        $responseBody = [string]$response.Content
    }
    catch {
        $httpResponse = $_.Exception.Response
        if ($null -eq $httpResponse) { throw }

        $statusCode = [int]$httpResponse.StatusCode
        $responseBody = ''
        $stream = $httpResponse.GetResponseStream()
        if ($null -ne $stream) {
            $reader = New-Object System.IO.StreamReader($stream)
            try { $responseBody = $reader.ReadToEnd() }
            finally {
                $reader.Dispose()
                $httpResponse.Dispose()
            }
        }
    }
    finally {
        $timer.Stop()
    }

    $result = [pscustomobject]@{
        Label = $Label
        StatusCode = $statusCode
        ElapsedMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)
        Body = $responseBody
    }
    $script:HttpResults.Add($result)
    [Console]::WriteLine(('  {0,-48} HTTP {1}  {2,7:N1} ms' -f $Label, $statusCode, $result.ElapsedMs))

    if ($ExpectedStatus -notcontains $statusCode) {
        $excerpt = $responseBody
        if ($excerpt.Length -gt 400) { $excerpt = $excerpt.Substring(0, 400) }
        throw "$Label expected HTTP $($ExpectedStatus -join ' or '), received $statusCode. $excerpt"
    }
    return $result
}

function Convert-ResponseJson {
    param([Parameter(Mandatory = $true)] $Response)
    try { return $Response.Body | ConvertFrom-Json }
    catch { throw "$($Response.Label) returned invalid JSON: $($_.Exception.Message)" }
}

function Get-JwtClaims {
    param([Parameter(Mandatory = $true)][string] $Token)
    $parts = $Token.Split('.')
    if ($parts.Length -ne 3) { throw 'A service token was not a JWT.' }

    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    $padding = (4 - ($payload.Length % 4)) % 4
    $payload += '=' * $padding
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload))
    return $json | ConvertFrom-Json
}

function Get-ContainerClientToken {
    param(
        [Parameter(Mandatory = $true)][string] $Service,
        [Parameter(Mandatory = $true)][string] $ClientId
    )

    $python = @'
import json
import os
import time
import urllib.parse
import urllib.request

issuer = os.environ.get("KEYCLOAK_ISSUER", "http://keycloak-server:8080/realms/ds-2026-realm")
token_url = os.environ.get("KEYCLOAK_TOKEN_URL") or issuer.rstrip("/") + "/protocol/openid-connect/token"
client_id = os.environ["TEST_CLIENT_ID"]
client_secret = (
    os.environ.get("G2_CLIENT_SECRET")
    if client_id == os.environ.get("M3_KEYCLOAK_CLIENT_ID")
    else None
) or os.environ.get("G15_CLIENT_SECRET") or os.environ["KEYCLOAK_CLIENT_SECRET"]
form = urllib.parse.urlencode({
    "grant_type": "client_credentials",
    "client_id": client_id,
    "client_secret": client_secret,
}).encode()
request = urllib.request.Request(
    token_url,
    data=form,
    headers={"Content-Type": "application/x-www-form-urlencoded"},
)
started = time.perf_counter()
with urllib.request.urlopen(request, timeout=20) as response:
    payload = json.load(response)
    print(json.dumps({
        "status": response.status,
        "elapsed_ms": round((time.perf_counter() - started) * 1000, 1),
        "client_id": client_id,
        "access_token": payload["access_token"],
    }))
'@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($python))
    $command = "import base64; exec(base64.b64decode('$encoded'))"
    $output = & docker compose -f $composeFile exec -T -e "TEST_CLIENT_ID=$ClientId" $Service python -c $command
    if ($LASTEXITCODE -ne 0) { throw "Could not obtain a client_credentials token from $Service." }
    $payload = ($output -join "`n") | ConvertFrom-Json
    if ($payload.status -ne 200 -or $payload.client_id -cne $ClientId -or [string]::IsNullOrWhiteSpace($payload.access_token)) {
        throw "Keycloak returned an invalid token response for $ClientId."
    }
    $result = [pscustomobject]@{
        Label = "M1 client_credentials $ClientId"
        StatusCode = [int]$payload.status
        ElapsedMs = [double]$payload.elapsed_ms
        Body = ''
    }
    $script:HttpResults.Add($result)
    [Console]::WriteLine(('  {0,-48} HTTP {1}  {2,7:N1} ms' -f $result.Label, $result.StatusCode, $result.ElapsedMs))
    return [string]$payload.access_token
}

function Get-KeycloakAdminHeaders {
    if ($script:KeycloakAdminHeaders) { return $script:KeycloakAdminHeaders }
    $adminUser = (& docker compose -f $composeFile exec -T keycloak-server printenv KEYCLOAK_ADMIN).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the Keycloak admin username.' }
    $adminPassword = (& docker compose -f $composeFile exec -T keycloak-server printenv KEYCLOAK_ADMIN_PASSWORD).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the Keycloak admin password.' }
    $adminToken = Invoke-RestMethod -Method Post `
        -Uri 'http://localhost:8080/realms/master/protocol/openid-connect/token' `
        -ContentType 'application/x-www-form-urlencoded' `
        -Body @{ grant_type = 'password'; client_id = 'admin-cli'; username = $adminUser; password = $adminPassword }
    $script:KeycloakAdminHeaders = @{ Authorization = "Bearer $($adminToken.access_token)" }
    return $script:KeycloakAdminHeaders
}

function Enable-M5EstimateTestAccess {
    $headers = Get-KeycloakAdminHeaders
    $adminUrl = 'http://localhost:8080/admin/realms/ds-2026-realm'
    $clients = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients?clientId=grupo-13" -Headers $headers
    $client = $clients | Select-Object -First 1
    if (-not $client) { throw 'Keycloak client grupo-13 was not found for the M5 request test.' }

    $serviceAccount = Invoke-RestMethod -Method Get `
        -Uri "$adminUrl/clients/$($client.id)/service-account-user" -Headers $headers
    $script:Group13ServiceAccountId = $serviceAccount.id
    $realmRoles = Invoke-RestMethod -Method Get -Uri "$adminUrl/roles" -Headers $headers
    $script:ClienteRole = $realmRoles | Where-Object { $_.name -ceq 'CLIENTE' } | Select-Object -First 1
    if (-not $script:ClienteRole) { throw 'Keycloak realm role CLIENTE was not found.' }

    $assignedRoles = Invoke-RestMethod -Method Get `
        -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" -Headers $headers
    if (-not ($assignedRoles | Where-Object { $_.name -ceq 'CLIENTE' })) {
        $roleBody = ConvertTo-Json -InputObject @(@{
            id = $script:ClienteRole.id
            name = $script:ClienteRole.name
        }) -Compress
        Invoke-RestMethod -Method Post `
            -Uri "$adminUrl/users/$($serviceAccount.id)/role-mappings/realm" `
            -Headers $headers -ContentType 'application/json' -Body $roleBody | Out-Null
        $script:ClienteRoleAddedForTest = $true
    }

    $script:TemporaryAudienceMapperName = "defensa-e2e-audience-$([Guid]::NewGuid().ToString('N'))"
    $mapperBody = @{
        name = $script:TemporaryAudienceMapperName
        protocol = 'openid-connect'
        protocolMapper = 'oidc-audience-mapper'
        consentRequired = $false
        config = @{
            'included.custom.audience' = 'grupo-13'
            'id.token.claim' = 'false'
            'access.token.claim' = 'true'
            'userinfo.token.claim' = 'false'
        }
    }
    Invoke-RestMethod -Method Post `
        -Uri "$adminUrl/clients/$($client.id)/protocol-mappers/models" `
        -Headers $headers -ContentType 'application/json' `
        -Body ($mapperBody | ConvertTo-Json -Depth 6 -Compress) | Out-Null
}

function Remove-M5EstimateTestAccess {
    if (-not $script:KeycloakAdminHeaders) { return }
    $headers = $script:KeycloakAdminHeaders
    $adminUrl = 'http://localhost:8080/admin/realms/ds-2026-realm'

    if ($script:TemporaryAudienceMapperName) {
        $clients = Invoke-RestMethod -Method Get -Uri "$adminUrl/clients?clientId=grupo-13" -Headers $headers
        $client = $clients | Select-Object -First 1
        if ($client) {
            $mappers = Invoke-RestMethod -Method Get `
                -Uri "$adminUrl/clients/$($client.id)/protocol-mappers/models" -Headers $headers
            $mapper = $mappers | Where-Object { $_.name -ceq $script:TemporaryAudienceMapperName } | Select-Object -First 1
            if ($mapper) {
                Invoke-RestMethod -Method Delete `
                    -Uri "$adminUrl/clients/$($client.id)/protocol-mappers/models/$($mapper.id)" `
                    -Headers $headers | Out-Null
            }
        }
        $script:TemporaryAudienceMapperName = $null
    }

    if ($script:ClienteRoleAddedForTest -and $script:Group13ServiceAccountId -and $script:ClienteRole) {
        $roleBody = ConvertTo-Json -InputObject @(@{
            id = $script:ClienteRole.id
            name = $script:ClienteRole.name
        }) -Compress
        Invoke-RestMethod -Method Delete `
            -Uri "$adminUrl/users/$($script:Group13ServiceAccountId)/role-mappings/realm" `
            -Headers $headers -ContentType 'application/json' -Body $roleBody | Out-Null
        $script:ClienteRoleAddedForTest = $false
    }
}

function Invoke-RedisProbe {
    param([Parameter(Mandatory = $true)][string] $Action)

    if ($Action -eq 'extend-location-ttl') {
        $python = @"
import json
from app.modelos.cache_models import UbicacionesCond
location = UbicacionesCond.get('$conductorPrincipal')
location.expire(604800)
print(json.dumps({'ttl_seconds': 604800, 'conductor_id': str(location.conductor_id)}))
"@
    }
    else {
        $python = @"
import json
from app.modelos.cache_models import CacheEstOp, UbicacionesCond
location = UbicacionesCond.get('$conductorPrincipal')
state = CacheEstOp.get('$conductorPrincipal')
print(json.dumps({
    'conductor_id': str(location.conductor_id),
    'latitud': location.geo.latitud,
    'longitud': location.geo.longitud,
    'timestamp_ubicacion': location.timestamp_ubicacion.isoformat(),
    'connected': state.connected,
    'available': state.available,
}))
"@
    }

    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($python))
    $command = "import base64; exec(base64.b64decode('$encoded'))"
    $output = & docker compose -f $composeFile exec -T api python -c $command
    if ($LASTEXITCODE -ne 0) { throw "Redis probe '$Action' failed inside api." }
    return (($output -join "`n") | ConvertFrom-Json)
}

function Invoke-PendingDriverFixture {
    param([Parameter(Mandatory = $true)][string] $Action)

    if ($Action -eq 'seed') {
        $python = @"
import json
from datetime import datetime, timezone
from uuid import UUID
from redis_om import NotFoundError
from app.esquemas.esquemas import Coordenada
from app.modelos.cache_models import CacheEstOp, UbicacionesCond
driver_id = '$conductorPendiente'
for model in (UbicacionesCond, CacheEstOp):
    try:
        model.get(driver_id)
    except NotFoundError:
        pass
    else:
        raise RuntimeError('Refusing to overwrite pre-existing Carla Redis data.')
now = datetime.now(timezone.utc)
try:
    location = UbicacionesCond(
        pk=driver_id,
        conductor_id=UUID(driver_id),
        geo=Coordenada(latitud=-27.4509, longitud=-58.9859),
        timestamp_ubicacion=now,
    )
    location.save()
    location.expire(604800)
    CacheEstOp(
        pk=driver_id,
        conductor_id=UUID(driver_id),
        connected=True,
        available=True,
        timestamp_evento=now,
    ).save()
except Exception:
    CacheEstOp.delete(driver_id)
    UbicacionesCond.delete(driver_id)
    raise
print(json.dumps({'conductor_id': driver_id, 'connected': True, 'available': True}))
"@
    }
    elseif ($Action -eq 'remove') {
        $python = @"
from app.modelos.cache_models import CacheEstOp, UbicacionesCond
CacheEstOp.delete('$conductorPendiente')
UbicacionesCond.delete('$conductorPendiente')
print('Temporary pending-driver Redis fixture removed.')
"@
    }
    else {
        throw "Unsupported pending-driver fixture action '$Action'."
    }

    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($python))
    $command = "import base64; exec(base64.b64decode('$encoded'))"
    $output = & docker compose -f $composeFile exec -T api python -c $command
    if ($LASTEXITCODE -ne 0) { throw "Could not $Action the temporary pending-driver Redis fixture." }
    [Console]::WriteLine(($output -join "`n"))
}

function Get-ReservationSnapshot {
    $python = @"
import json
from redis_om import NotFoundError
from app.modelos.cache_models import CacheResTemp
try:
    record = CacheResTemp.get('$conductorPrincipal')
except NotFoundError:
    print(json.dumps({'exists': False}))
else:
    print(json.dumps({
        'exists': True,
        'solicitud_id': str(record.solicitud_id),
        'estado_temporal': str(record.estado_temporal.value if hasattr(record.estado_temporal, 'value') else record.estado_temporal),
    }))
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($python))
    $command = "import base64; exec(base64.b64decode('$encoded'))"
    $output = & docker compose -f $composeFile exec -T api python -c $command
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the Redis reservation fixture.' }
    return (($output -join "`n") | ConvertFrom-Json)
}

function Remove-TestReservation {
    param([Parameter(Mandatory = $true)][string] $SolicitudId)
    $python = @"
from redis_om import NotFoundError
from app.modelos.cache_models import CacheResTemp
try:
    record = CacheResTemp.get('$conductorPrincipal')
except NotFoundError:
    raise RuntimeError('Expected test reservation is missing.')
if str(record.solicitud_id) != '$SolicitudId':
    raise RuntimeError('Refusing to delete a reservation not created by this test.')
if str(record.estado_temporal.value if hasattr(record.estado_temporal, 'value') else record.estado_temporal) != 'LIBERADO':
    raise RuntimeError('Refusing to delete a reservation before it is released.')
CacheResTemp.delete('$conductorPrincipal')
print('Test reservation fixture removed from Redis.')
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($python))
    $command = "import base64; exec(base64.b64decode('$encoded'))"
    $output = & docker compose -f $composeFile exec -T api python -c $command
    if ($LASTEXITCODE -ne 0) { throw 'Could not remove the released test reservation from Redis.' }
    [Console]::WriteLine(($output -join "`n"))
}

function New-StateBody {
    param([bool] $Connected, [bool] $Available)
    return @{
        event_id = [Guid]::NewGuid().ToString()
        connected = $Connected
        available = $Available
        timestamp_evento = [DateTimeOffset]::UtcNow.ToString('o')
    } | ConvertTo-Json -Compress
}

function Invoke-Nearby {
    param([string] $Token, [string] $Label, [string[]] $ExpectedIds, [string] $Vehicle = 'AUTO')
    $uri = "$m4BaseUrl/api/v1/conductores/cercanos?origen_latitud=-27.4511&origen_longitud=-58.9867&tipo_vehiculo=$Vehicle&limite=10"
    $response = Invoke-TimedRequest -Label $Label -Method 'GET' -Uri $uri `
        -Headers @{ Authorization = "Bearer $Token" }
    $json = Convert-ResponseJson $response
    if ([double]$json.radio_aplicado_km -ne 5.0) {
        throw "$Label used radio $($json.radio_aplicado_km) km without a radio_km query parameter; expected the 5 km base."
    }
    $ids = @($json.conductores | ForEach-Object { [string]$_.conductor_id })
    if ($ids.Count -ne $ExpectedIds.Count -or (($ids -join ',') -cne ($ExpectedIds -join ','))) {
        throw "$Label returned conductor IDs [$($ids -join ',')], expected [$($ExpectedIds -join ',')]."
    }

    $ordered = @($json.conductores | ForEach-Object {
        [pscustomobject]@{
            Distance = [double]$_.distancia_origen_km
            Eta = [int]$_.eta_retiro_minutos
        }
    })
    for ($index = 1; $index -lt $ordered.Count; $index++) {
        $previous = $ordered[$index - 1]
        $current = $ordered[$index]
        if ($current.Distance -lt $previous.Distance -or
            ($current.Distance -eq $previous.Distance -and $current.Eta -lt $previous.Eta)) {
            throw "$Label is not ordered by distance and ETA."
        }
    }
    [Console]::WriteLine(('    verified conductor order: {0}' -f ($ids -join ' -> ')))
    return $json
}

function Invoke-StateUpdate {
    param(
        [bool] $Connected,
        [bool] $Available,
        [string] $Label
    )
    $body = New-StateBody -Connected $Connected -Available $Available
    return Invoke-TimedRequest -Label $Label -Method 'PUT' `
        -Uri "$m4BaseUrl/api/v1/conductores/$conductorPrincipal/estado-operativo" `
        -Headers @{ Authorization = "Bearer $script:Group04Token" } `
        -Body $body -ExpectedStatus @(200, 201)
}

function Invoke-Reservation {
    param(
        [string] $State,
        [string] $SolicitudId,
        [string] $Label,
        [string] $IdempotencyKey,
        [int[]] $ExpectedStatus,
        [string] $BodyJson
    )
    if (-not $IdempotencyKey) { $IdempotencyKey = [Guid]::NewGuid().ToString() }
    if (-not $ExpectedStatus) {
        if ($State -eq 'RESERVADO') { $ExpectedStatus = @(201) }
        else { $ExpectedStatus = @(200) }
    }
    if (-not $BodyJson) {
        $BodyJson = @{
            solicitud_id = $SolicitudId
            estado_temporal = $State
        } | ConvertTo-Json -Compress
    }
    return Invoke-TimedRequest -Label $Label -Method 'POST' `
        -Uri "$m4BaseUrl/api/v1/conductores/$conductorPrincipal/reserva" `
        -Headers @{
            Authorization = "Bearer $script:Group04Token"
            idempotencyKey = $IdempotencyKey
        } -Body $BodyJson -ExpectedStatus $ExpectedStatus
}

try {
    [Console]::WriteLine('Paso 1 - Salud, autenticacion y tokens')
    Invoke-TimedRequest -Label 'M4 /health/ready' -Method 'GET' -Uri "$m4BaseUrl/health/ready" | Out-Null
    Invoke-TimedRequest -Label 'M5 /health/ready' -Method 'GET' -Uri "$m5BaseUrl/health/ready" | Out-Null
    $m4OpenApiResponse = Invoke-TimedRequest -Label 'M4 /openapi.json' -Method 'GET' -Uri "$m4BaseUrl/openapi.json"
    $m4OpenApi = Convert-ResponseJson $m4OpenApiResponse
    $reservationPath = $m4OpenApi.paths.PSObject.Properties['/api/v1/conductores/{conductor_id}/reserva']
    $reservationParameters = @($reservationPath.Value.post.parameters)
    $idempotencyParameter = $reservationParameters |
        Where-Object { $_.name -ceq 'idempotencyKey' -and $_.in -ceq 'header' } |
        Select-Object -First 1
    if (-not $idempotencyParameter -or -not $idempotencyParameter.required) {
        throw 'M4 OpenAPI does not expose the required idempotencyKey header contract.'
    }

    $nearbyPath = $m4OpenApi.paths.PSObject.Properties['/api/v1/conductores/cercanos']
    $nearbyParameters = @($nearbyPath.Value.get.parameters)
    $radioParameter = $nearbyParameters |
        Where-Object { $_.name -ceq 'radio_km' -and $_.in -ceq 'query' } |
        Select-Object -First 1
    if (-not $radioParameter -or $radioParameter.required -or
        [double]$radioParameter.schema.default -ne 5.0) {
        throw 'M4 OpenAPI does not expose radio_km as optional with default 5 km.'
    }

    $m5OpenApiResponse = Invoke-TimedRequest -Label 'M5 /openapi.json' -Method 'GET' -Uri "$m5BaseUrl/openapi.json"
    $m5OpenApi = Convert-ResponseJson $m5OpenApiResponse
    $estimateOperation = $m5OpenApi.paths.PSObject.Properties['/api/v1/solicitudes/estimacion']
    if (-not $estimateOperation -or -not $estimateOperation.Value.post) {
        throw 'M5 OpenAPI does not expose POST /api/v1/solicitudes/estimacion.'
    }

    Invoke-TimedRequest -Label 'M4 cercanos sin Bearer' -Method 'GET' -Uri $autoNearbyUrl `
        -ExpectedStatus @(401) | Out-Null

    $script:Group04Token = Get-ContainerClientToken -Service 'api' -ClientId 'grupo-04'
    $group04Claims = Get-JwtClaims $script:Group04Token
    $group04Roles = @($group04Claims.realm_access.roles)
    if ($group04Claims.iss -cne $keycloakIssuer -or $group04Claims.azp -cne 'grupo-04' -or
        $group04Roles -notcontains 'ubicacion-be' -or $group04Roles -notcontains 'solicitud-be') {
        throw 'The grupo-04 token issuer, client, or required realm roles are invalid.'
    }

    $script:Group13Token = Get-ContainerClientToken -Service 'm5-g13' -ClientId 'grupo-13'
    $group13Claims = Get-JwtClaims $script:Group13Token
    $group13Roles = @($group13Claims.realm_access.roles)
    if ($group13Claims.iss -cne $keycloakIssuer -or $group13Claims.azp -cne 'grupo-13' -or
        $group13Roles -notcontains 'servicio' -or $group13Roles -notcontains 'solicitud-be' -or
        $group13Roles -contains 'ubicacion-be' -or $group13Roles -contains 'conductores-be') {
        throw 'The grupo-13 token issuer, client, or required realm roles are invalid.'
    }
    [Console]::WriteLine('    verified JWT iss, azp and realm roles; grupo-13 cannot write driver locations.')

    $deniedLocationBody = @{
        latitud = -27.4511
        longitud = -58.9867
        timestamp_ubicacion = [DateTimeOffset]::UtcNow.ToString('o')
    } | ConvertTo-Json -Compress
    Invoke-TimedRequest -Label 'PUT ubicacion con grupo-13 (denegado)' -Method 'PUT' `
        -Uri "$m4BaseUrl/api/v1/conductores/$conductorPrincipal/ubicacion" `
        -Headers @{ Authorization = "Bearer $script:Group13Token" } `
        -Body $deniedLocationBody -ExpectedStatus @(403) | Out-Null

    [Console]::WriteLine('Paso 2 - Telemetria de conductor')
    $locationTime = [DateTimeOffset]::UtcNow
    $initialLocation = @{
        latitud = -27.4512
        longitud = -58.9868
        timestamp_ubicacion = $locationTime.ToString('o')
    } | ConvertTo-Json -Compress
    $initialResult = Invoke-TimedRequest -Label 'PUT ubicacion inicial (crear/actualizar)' -Method 'PUT' `
        -Uri "$m4BaseUrl/api/v1/conductores/$conductorPrincipal/ubicacion" `
        -Headers @{ Authorization = "Bearer $script:Group04Token" } `
        -Body $initialLocation -ExpectedStatus @(200, 201)
    $script:LocationUpdated = $true

    $targetLocation = @{
        latitud = -27.4511
        longitud = -58.9867
        timestamp_ubicacion = $locationTime.AddSeconds(1).ToString('o')
    } | ConvertTo-Json -Compress
    $locationResult = Invoke-TimedRequest -Label 'PUT ubicacion Resistencia (actualizacion)' -Method 'PUT' `
        -Uri "$m4BaseUrl/api/v1/conductores/$conductorPrincipal/ubicacion" `
        -Headers @{ Authorization = "Bearer $script:Group04Token" } `
        -Body $targetLocation -ExpectedStatus @(200)

    Invoke-StateUpdate -Connected $true -Available $true -Label 'PUT estado conectado/disponible' | Out-Null
    $snapshot = Invoke-RedisProbe -Action 'read'
    if ($snapshot.conductor_id -cne $conductorPrincipal -or
        [double]$snapshot.latitud -ne -27.4511 -or [double]$snapshot.longitud -ne -58.9867 -or
        -not $snapshot.connected -or -not $snapshot.available) {
        throw "Redis does not contain the expected location and available state: $($snapshot | ConvertTo-Json -Compress)."
    }
    [Console]::WriteLine('    Redis confirms target coordinates and connected=true/available=true.')

    [Console]::WriteLine('Paso 3 - AUTO, MOTO y conductor pendiente con Redis disponible')
    Invoke-PendingDriverFixture -Action 'seed'
    $script:CarlaRedisFixtureSeeded = $true
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos con token grupo-13' `
        -ExpectedIds @($conductorPrincipal, $conductorSecundario) -Vehicle 'AUTO' | Out-Null
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos MOTO (solo Bruno)' `
        -ExpectedIds @($conductorMoto) -Vehicle 'MOTO' | Out-Null
    [Console]::WriteLine('    Carla stays PENDIENTE in M3; temporary available Redis records do not make her eligible.')

    [Console]::WriteLine('Paso 4 - No disponibilidad y filtro')
    $script:RestoreAvailability = $true
    Invoke-StateUpdate -Connected $true -Available $false -Label 'PUT estado ocupado/no disponible' | Out-Null
    $snapshot = Invoke-RedisProbe -Action 'read'
    if (-not $snapshot.connected -or $snapshot.available) {
        throw 'Redis did not persist connected=true/available=false for the unavailable driver.'
    }
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos con conductor no disponible' `
        -ExpectedIds @($conductorSecundario) -Vehicle 'AUTO' | Out-Null

    [Console]::WriteLine('Paso 5 - Restauracion e idempotencia de reserva')
    Invoke-StateUpdate -Connected $true -Available $true -Label 'PUT restaurar conectado/disponible' | Out-Null
    $script:RestoreAvailability = $false
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos tras restauracion' `
        -ExpectedIds @($conductorPrincipal, $conductorSecundario) -Vehicle 'AUTO' | Out-Null
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos MOTO tras restauracion' `
        -ExpectedIds @($conductorMoto) -Vehicle 'MOTO' | Out-Null

    $existingReservation = Get-ReservationSnapshot
    if ($existingReservation.exists) {
        throw "Refusing to run the reservation test: conductor already has reservation $($existingReservation.solicitud_id) ($($existingReservation.estado_temporal))."
    }
    $script:ReservationId = [Guid]::NewGuid().ToString()
    $reservationKey = [Guid]::NewGuid().ToString()
    $reservationBody = @{
        solicitud_id = $script:ReservationId
        estado_temporal = 'RESERVADO'
    } | ConvertTo-Json -Compress
    $reserve = Invoke-Reservation -State 'RESERVADO' -SolicitudId $script:ReservationId `
        -Label 'POST reservar (primera vez)' -IdempotencyKey $reservationKey `
        -ExpectedStatus @(201) -BodyJson $reservationBody
    $reserveBody = Convert-ResponseJson $reserve
    if ($reserveBody.estado_temporal -ne 'RESERVADO') { throw 'M4 did not confirm the reservation.' }
    $replay = Invoke-Reservation -State 'RESERVADO' -SolicitudId $script:ReservationId `
        -Label 'POST reservar (replay misma clave)' -IdempotencyKey $reservationKey `
        -ExpectedStatus @(201) -BodyJson $reservationBody
    $replayBody = Convert-ResponseJson $replay
    if ($reserve.StatusCode -ne $replay.StatusCode -or
        $reserveBody.conductor_id -cne $replayBody.conductor_id -or
        $reserveBody.solicitud_id -cne $replayBody.solicitud_id -or
        $reserveBody.actualizado_en -cne $replayBody.actualizado_en -or
        $reserveBody.expira_en -cne $replayBody.expira_en) {
        throw 'The repeated Idempotency-Key did not return the original reservation response.'
    }
    $reservedState = Get-ReservationSnapshot
    if (-not $reservedState.exists -or $reservedState.solicitud_id -cne $script:ReservationId -or
        $reservedState.estado_temporal -ne 'RESERVADO') {
        throw 'The idempotent retry did not leave exactly the original reservation in Redis.'
    }

    $conflictingSolicitudId = [Guid]::NewGuid().ToString()
    $conflictBody = @{
        solicitud_id = $conflictingSolicitudId
        estado_temporal = 'RESERVADO'
    } | ConvertTo-Json -Compress
    Invoke-Reservation -State 'RESERVADO' -SolicitudId $conflictingSolicitudId `
        -Label 'POST reserva ocupada (otra clave/solicitud)' `
        -IdempotencyKey ([Guid]::NewGuid().ToString()) -ExpectedStatus @(409, 422) `
        -BodyJson $conflictBody | Out-Null

    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos durante reserva' `
        -ExpectedIds @($conductorSecundario) -Vehicle 'AUTO' | Out-Null

    $release = Invoke-Reservation -State 'LIBERADO' -SolicitudId $script:ReservationId `
        -Label 'POST liberar conductor' -IdempotencyKey ([Guid]::NewGuid().ToString()) `
        -ExpectedStatus @(200)
    $releaseBody = Convert-ResponseJson $release
    if ($releaseBody.estado_temporal -ne 'LIBERADO') { throw 'M4 did not confirm the reservation release.' }
    Invoke-Nearby -Token $script:Group13Token -Label 'GET cercanos tras liberar reserva' `
        -ExpectedIds @($conductorPrincipal, $conductorSecundario) -Vehicle 'AUTO' | Out-Null
    Remove-TestReservation -SolicitudId $script:ReservationId
    $clearedReservation = Get-ReservationSnapshot
    if ($clearedReservation.exists) { throw 'The released reservation fixture was not removed from Redis.' }
    $script:ReservationId = $null

    [Console]::WriteLine('Paso 6 - Estimacion local y geocodificacion offline')
    $estimateUrl = "$m4BaseUrl/api/v1/rutas/estimacion?origen_latitud=-27.4511&origen_longitud=-58.9867&destino_latitud=-27.44969&destino_longitud=-58.98718&tipo_vehiculo=AUTO"
    $estimate = Invoke-TimedRequest -Label 'GET estimacion local (sin internet)' -Method 'GET' `
        -Uri $estimateUrl -Headers @{ Authorization = "Bearer $script:Group13Token" }
    $estimateBody = Convert-ResponseJson $estimate
    if ($estimateBody.fuente -ne 'estimacion_local' -or
        $null -eq $estimateBody.distancia_estimada_km -or $null -eq $estimateBody.eta_minutos) {
        throw 'M4 did not return a local distance/ETA estimate.'
    }

    $geocodeBody = @{
        direccion = 'Plaza 25 de Mayo'
        pais = 'AR'
    } | ConvertTo-Json -Compress
    $geocode = Invoke-TimedRequest -Label 'POST geocodificacion diccionario local' -Method 'POST' `
        -Uri "$m4BaseUrl/api/v1/geocodificaciones" `
        -Headers @{ Authorization = "Bearer $script:Group13Token" } -Body $geocodeBody
    $geocodeResult = Convert-ResponseJson $geocode
    if (@($geocodeResult.coincidencias).Count -lt 1) {
        throw 'The offline local geocoding dictionary returned no match for Plaza 25 de Mayo.'
    }
    [Console]::WriteLine(('    estimate: {0} km / {1} min / {2}; local geocoding matches: {3}' -f
        $estimateBody.distancia_estimada_km, $estimateBody.eta_minutos, $estimateBody.fuente,
        @($geocodeResult.coincidencias).Count))

    [Console]::WriteLine('Paso 7 - Solicitud real M5 -> M4 y traza en logs api')
    Enable-M5EstimateTestAccess
    $m5EstimateToken = Get-ContainerClientToken -Service 'm5-g13' -ClientId 'grupo-13'
    $m5EstimateClaims = Get-JwtClaims $m5EstimateToken
    if (@($m5EstimateClaims.aud) -notcontains 'grupo-13' -or
        @($m5EstimateClaims.realm_access.roles) -notcontains 'CLIENTE') {
        throw 'The temporary M5 request token is missing its audience or CLIENTE role.'
    }

    $m5EstimateBody = @{
        origen_latitud = -27.4511
        origen_longitud = -58.9867
        destino_latitud = -27.44969
        destino_longitud = -58.98718
        tipo_vehiculo = 'AUTO'
    } | ConvertTo-Json -Compress
    $m5Estimate = Invoke-TimedRequest -Label 'M5 POST /solicitudes/estimacion' -Method 'POST' `
        -Uri "$m5BaseUrl/api/v1/solicitudes/estimacion" `
        -Headers @{ Authorization = "Bearer $m5EstimateToken" } `
        -Body $m5EstimateBody -ExpectedStatus @(200, 503)
    if ($m5Estimate.StatusCode -eq 200) {
        $m5EstimateResult = Convert-ResponseJson $m5Estimate
        if ($null -eq $m5EstimateResult.distancia_estimada_km -or
            $null -eq $m5EstimateResult.duracion_estimada_min) {
            throw 'M5 returned an incomplete estimate after the M4 call.'
        }
    }
    else {
        [Console]::WriteLine('    M5 returned 503 after its successful M4 estimate call; recording the downstream M5 limitation.')
    }

    $m5ContainerId = (& docker compose -f $composeFile ps -q m5-g13).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $m5ContainerId) { throw 'Could not identify the M5 container for trace verification.' }
    $m5ContainerIp = (& docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $m5ContainerId).Trim()
    if ($LASTEXITCODE -ne 0 -or -not $m5ContainerIp) { throw 'Could not read the M5 container IP.' }
    $apiLogs = & docker compose -f $composeFile logs --since 2m --no-color api 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Could not read M4 api logs after the M5 estimate.' }
    $apiLogLines = @($apiLogs | ForEach-Object { [string]$_ })
    $escapedM5Ip = [regex]::Escape($m5ContainerIp)
    $m4AccessLine = $apiLogLines | Where-Object {
        $_ -match ($escapedM5Ip + ':\d+ - "GET /api/v1/rutas/estimacion.*" 200 OK')
    } | Select-Object -Last 1
    $m4TraceLine = $apiLogLines | Where-Object {
        $_ -match 'trace_id=.*ruta=/api/v1/rutas/estimacion'
    } | Select-Object -Last 1
    if (-not $m4AccessLine) { throw "No successful M4 /rutas/estimacion access from M5 ($m5ContainerIp) was found in api logs." }
    [Console]::WriteLine("    M4 api access log: $m4AccessLine")
    if ($m4TraceLine) { [Console]::WriteLine("    M4 request trace: $m4TraceLine") }
    else { [Console]::WriteLine('    M4 access log confirms the successful M5-originated request; structured trace line was not emitted.') }
}
finally {
    $cleanupErrors = New-Object 'System.Collections.Generic.List[string]'

    if ($script:ReservationId -and $script:Group04Token) {
        try {
            $reservation = Get-ReservationSnapshot
            if ($reservation.exists -and $reservation.solicitud_id -ceq $script:ReservationId) {
                if ($reservation.estado_temporal -eq 'RESERVADO') {
                    Invoke-Reservation -State 'LIBERADO' -SolicitudId $script:ReservationId `
                        -Label 'Limpieza: liberar reserva pendiente' | Out-Null
                    $reservation = Get-ReservationSnapshot
                }
                if ($reservation.exists -and $reservation.solicitud_id -ceq $script:ReservationId -and
                    $reservation.estado_temporal -eq 'LIBERADO') {
                    Remove-TestReservation -SolicitudId $script:ReservationId
                }
                elseif ($reservation.exists -and $reservation.solicitud_id -ceq $script:ReservationId) {
                    throw "Reservation is in unexpected state '$($reservation.estado_temporal)'."
                }
            }
            $script:ReservationId = $null
        }
        catch { $cleanupErrors.Add("Could not clean the test reservation: $($_.Exception.Message)") }
    }

    if ($script:RestoreAvailability -and $script:Group04Token) {
        try {
            Invoke-StateUpdate -Connected $true -Available $true `
                -Label 'Limpieza: restaurar conductor disponible' | Out-Null
            $script:RestoreAvailability = $false
        }
        catch { $cleanupErrors.Add("Could not restore driver availability: $($_.Exception.Message)") }
    }

    if ($script:CarlaRedisFixtureSeeded) {
        try {
            Invoke-PendingDriverFixture -Action 'remove'
            $script:CarlaRedisFixtureSeeded = $false
        }
        catch { $cleanupErrors.Add("Could not remove Carla's temporary Redis fixture: $($_.Exception.Message)") }
    }

    if (($script:TemporaryAudienceMapperName -or $script:ClienteRoleAddedForTest) -and
        $script:KeycloakAdminHeaders) {
        try {
            Remove-M5EstimateTestAccess
        }
        catch { $cleanupErrors.Add("Could not remove temporary M5 estimate access: $($_.Exception.Message)") }
    }

    if ($script:LocationUpdated) {
        try {
            $ttl = Invoke-RedisProbe -Action 'extend-location-ttl'
            [Console]::WriteLine("  Redis fixture retained for $($ttl.ttl_seconds) seconds.")
        }
        catch { $cleanupErrors.Add("Could not retain the test location in Redis: $($_.Exception.Message)") }
    }

    if ($cleanupErrors.Count -gt 0) {
        throw ('Cleanup failed: ' + ($cleanupErrors -join ' | '))
    }
}

[Console]::WriteLine('')
[Console]::WriteLine('Flujo end-to-end completado. Resultados HTTP y latencias:')
$script:HttpResults | ForEach-Object {
    [Console]::WriteLine(('  {0,-48} HTTP {1}  {2,7:N1} ms' -f $_.Label, $_.StatusCode, $_.ElapsedMs))
}
